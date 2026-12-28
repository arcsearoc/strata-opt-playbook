---
name: optimization-playbook
description: A general playbook for tuning inference services. Covers freezing a baseline, classifying bottlenecks, single-variable experiments, service switching, download and startup troubleshooting, plus the engine's built-in tuning, benchmarks, parameter sweeps, and tunable feature parameters. Use when the user wants to deploy or optimize a local inference service, improve decode/prefill, troubleshoot API/VRAM/context issues, or start systematic tuning.
---

# Optimization Playbook

Anyone can start tuning on their own machine with this skill. Check the live state first, then change one item; numbers must be remeasured on this machine.

Read in this order:

1. Tuning workflow
2. Check the live state first
3. Command templates
4. Service switching principles
5. Troubleshooting
6. Tuning methods
7. Built-in engine tools
8. Engine feature parameters
9. Notes

## When to use / when not to use

- **Use**: deploying, restarting, or switching models for a local or LAN inference service; optimizing decode / prefill / TTFT / VRAM; troubleshooting API failures, context overflow, interrupted downloads, and similar issues; calling the engine's built-in tuning, benchmark, and sweep tools.
- **Do not use**: training or fine-tuning; treating scores from another environment as the target for your own machine; changing several parameters in a row before recording a baseline.

## How to use

1. Place this file where the Agent can read it, or unzip the zip / `.skill` and read the `SKILL.md` inside.
2. Look up the matching topic in this file: tuning workflow, command templates, troubleshooting, tuning methods, built-in engine tools, engine feature parameters.
3. Hosts, paths, ports, model names, and keys in every command are placeholders; replace them with your own values before running.
4. Put keys, passwords, and tokens only in environment variables or a local secret file. Do not write them into the skill, log excerpts, or chat replies.

## Tuning workflow

Copy and track:

```
- [ ] 1. 记录现场：引擎版本、模型与量化、上下文、KV、投机、功耗、驱动、并发、冷/暖
- [ ] 2. 冻结基线：同一负载至少重复测量，得到噪声范围
- [ ] 3. 分类瓶颈：单流 decode、并发、prefill/TTFT、显存墙、启动恢复
- [ ] 4. 选杠杆：配置 → 调度 → 内存/量化 → 内核
- [ ] 5. 单变量 A/B：同会话交错，保留回滚路径
- [ ] 6. 过门：正确性/质量不掉，收益超出噪声
- [ ] 7. 写回：生效参数以启动日志和实际产物为准
```

## 1. Freeze the baseline

Record these fields. If any is missing, fill it in before changing anything:

- Engine and component versions
- Model, quantization, and whether the weight path is complete
- Context limit, KV precision, and residency policy
- Speculative / draft configuration
- Prefill chunk or equivalent batch size
- GPU model class, driver, power limit, and whether the desktop or other processes occupy VRAM
- System memory, and whether the disk is the one that holds the model and spill
- Load: prompt length, output length, cold/warm, concurrency, thinking on/off, corpus type

The baseline must include at least:

| Metric | How to measure |
|---|---|
| decode tok/s | Fixed output length; drop the first cold start |
| prefill tok/s / TTFT | Cold prompt with `reused=0` |
| Peak VRAM | Note whether this is the whole GPU or the process |
| Quality | Paired comparison on a task set or fixed prompts |

Repeat the same configuration to get the noise range. Any later “improvement” must exceed that range.

## 2. Classify the bottleneck

| Load | Look at first |
|---|---|
| Single-stream decode | Weight bandwidth, expert hits, draft accept length, per-token launch overhead |
| Concurrency | Whether aggregate throughput rises with stream count; whether scheduling and graph replay sit idle |
| prefill / TTFT | Chunk, attention and dequantization cost, whether an existing prefix is being recomputed |
| VRAM wall | Whether weights + KV + workspace + cache are full |
| Startup / restore | Cold prefill time vs cache-load time |

Handle the large-share, low-risk items first.

## 3. Lever order

1. **Configuration**: context, chunk, speculative window, cache capacity, thinking switch, power limit
2. **Scheduling and runtime**: batching, graph capture, hiding waits
3. **Data and memory**: quantization, KV tiering, expert cache, session spill
4. **Kernels**: only after the layers above are exhausted and you have a bitwise or quality criterion

If this machine's engine provides auto-tuning or calibration, first use `--plan` to see candidates, then measure; still retest the result with this workflow. Programs are in “Built-in engine tools”; parameters are in “Engine feature parameters”.

If the expected gain is smaller than the noise, do not open the item.

## 4. Experiment discipline

- Same session, interleaved comparison
- Reset state for each arm; do not mix other load during measurement
- Repeat end-to-end at least several times; report the median and the spread
- After a change, use the startup log to confirm the parameter actually took effect
- On failure, roll back immediately to the baseline configuration

## 5. Acceptance

- The performance gain exceeds the noise
- Lossless items produce identical output; lossy items do not show a clear quality regression
- The service can still start, and the API returns success
- Documentation states the applicable conditions and the rollback method

If two consecutive rounds show no significant gain, stop this direction and move to the next larger-share bottleneck.

## Check the live state first

```bash
# 服务与 GPU
systemctl is-active <service-a> <service-b>
nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader

# OpenAI 兼容接口
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"
```

Confirm: which service is running, the model `id`, `context_length`, remaining VRAM, and the power limit. The model name the client fills in must equal the server `id`; do not fill in the weight file name.

## Command templates

Replace `${...}` with your own values. Do not write passwords into shareable command-history text; prefer key login or environment variables.

## Connect and inspect the live state

```bash
ssh "${SSH_USER}@${HOST}" 'hostname; nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader; free -h'
ssh "${SSH_USER}@${HOST}" 'systemctl is-active <service>; systemctl is-enabled <service>; ss -lntp | grep "${PORT}"'
```

## Read configuration and logs

```bash
ssh "${SSH_USER}@${HOST}" 'systemctl cat <service>'
ssh "${SSH_USER}@${HOST}" 'python3 -m json.tool "${CONFIG_JSON}"'
ssh "${SSH_USER}@${HOST}" 'tail -n 80 "${LOG_FILE}"'
```

When reading JSON, strip secret fields before displaying it.

## Start, stop, and switch

```bash
# 停当前服务并等待显存释放
ssh "${SSH_USER}@${HOST}" 'sudo systemctl stop <current-service>'
ssh "${SSH_USER}@${HOST}" 'nvidia-smi --query-gpu=memory.used --format=csv,noheader,nounits'

# 启动目标服务
ssh "${SSH_USER}@${HOST}" 'sudo systemctl start <target-service>'

# 轮询就绪
curl -sS -o /dev/null -w "%{http_code}\n" \
  -H "Authorization: Bearer ${API_KEY}" \
  "http://${HOST}:${PORT}/v1/models"
```

Boot default:

```bash
sudo systemctl enable <default-service>
sudo systemctl disable <standby-service>
```

## API acceptance

```bash
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"

curl -sS "http://${HOST}:${PORT}/v1/chat/completions" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"model":"'"${MODEL_ID}"'","messages":[{"role":"user","content":"ping"}],"max_tokens":32}'
```

A wrong key should fail; the correct key should return 200, and `model` should equal the server id.

## Download weights

```bash
# 进度可见、可续传
curl -C - -L --fail --retry 8 --retry-all-errors \
  -o "${MODEL_DIR}/${WEIGHT_FILE}" \
  "${DOWNLOAD_URL}"

# 完成后核对大小
stat -c%s "${MODEL_DIR}/${WEIGHT_FILE}"
```

If the downloader creates a sparse temporary file, first confirm that what has been downloaded is a contiguous prefix, then decide whether resume is safe.

## Single-variable change

```bash
cp "${CONFIG_JSON}" "${CONFIG_JSON}.bak"
# 只改一个字段，例如上下文、chunk 或某个环境开关
sudo systemctl restart <service>
# 用日志和 /metrics 确认新值已生效，再测基线同一负载
```

## Power and host state

```bash
nvidia-smi --query-gpu=power.limit,power.draw,clocks.sm --format=csv
# 仅在用户明确要求时调整
sudo nvidia-smi -pl "${POWER_LIMIT_W}"
```

After adjusting, remeasure the same baseline load and confirm the service still returns success.

## Built-in engine tuning entry points

Replace `${ENGINE_CLI}`, `${ENGINE_BIN}`, and `${CONTROL_DIR}` with the actual paths on this machine. Run `--help` first; do not call a subcommand that is not listed.

```bash
"${ENGINE_CLI}" --help
"${ENGINE_CLI}" tune --help
"${ENGINE_BIN}" --help

# 自动调参：先计划，再测量
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --plan
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode quick --use chat
"${ENGINE_CLI}" tune report
"${ENGINE_CLI}" presets effective "${TUNE_TARGET}"

# 有界扫描
"${ENGINE_CLI}" tune plan --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}"
"${ENGINE_CLI}" tune run --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" --mode protocol

# 校准与基准
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --plan
"${ENGINE_CLI}" bench run --url "http://${HOST}:${PORT}" --no-start
"${PYTHON}" "${QUICK_BENCH_PY}" --url "http://${HOST}:${PORT}"

# 只读探测
"${ENGINE_CLI}" doctor --live
"${ENGINE_CLI}" topo --json
"${ENGINE_CLI}" status --url "http://${HOST}:${PORT}" --output json
```

Full details are in “Built-in engine tools”. Parameter meanings are in “Engine feature parameters”.

## Service switching principles

On the same GPU and the same port, usually only one inference service can run.

1. Stop the current service.
2. Wait until VRAM drops to the idle threshold.
3. Start the target service.
4. Poll `/v1/models` until it succeeds.
5. If you need to change the boot default, then change enable/disable; a temporary switch should not change autostart unless the user explicitly asks.

Commands are in “Command templates” above.

## Troubleshooting

1. Whether the process is up, whether the port is listening, and whether it is bound only to loopback.
2. Whether the API key matches the server; a wrong key should return 401.
3. Whether the model id matches.
4. Whether the request exceeds the context; most engines do not truncate automatically.
5. Whether the logs show OOM, an interrupted download, or a proxy or DNS problem.
6. Whether the Host of the reverse proxy or tunnel is on the allow list.

Look up by symptom; do not change parameters first.

## Service unreachable

1. Whether the process exists and the port is listening.
2. Whether the listen address is `0.0.0.0` or only `127.0.0.1`. When LAN access fails, check this first.
3. Whether the local firewall, reverse proxy, or tunnel forwards to the correct port.
4. Whether the request Host is on the service allow list; a tunnel domain missing from the list commonly yields 403.

## 401 / key not taking effect

1. Whether the client key matches the server configuration.
2. Whether a restart still reads the old configuration or old environment variables.
3. Whether a newly auto-generated key overwrote the old key the client is still using.
4. Test once with the correct key and once with a wrong key before changing configuration.

## 404 / model not found

The client model name must equal the `id` returned by `/v1/models`. The weight file name, display name, and quantization suffix may all differ from the server id. The service itself may be healthy.

## 400 / context overflow

When the request token count plus the reserved generation length exceeds the window, the engine may reject the request instead of truncating. Handle it by shortening the session, starting a new conversation, or, if VRAM allows, raising the context limit and then remeasuring speed and VRAM.

## Startup failure or OOM

1. First stop other services occupying the same GPU, and confirm VRAM has been released.
2. Lower context, chunk, concurrency, or vision-module usage, then start again.
3. Before increasing chunk or context, check free VRAM; being able to start does not mean a steady-state request will not OOM.
4. After a failure, return to the previous configuration that could start.

## Slow download, interruption, or false completion

1. Check whether the proxy, DNS, and mirror are reachable.
2. Resume with a Range-capable method, and verify the target byte count.
3. A sparse file’s “logical size” may be far larger than the real downloaded prefix; do not resume from that size.
4. The download must show progress; after it finishes, verify the size, then start the service.

## Speed suddenly drops

1. Confirm that the current model, context, chunk, speculation, and power match the baseline.
2. Check whether a mid-test configuration is running; the window shown by the web UI or API may have been changed temporarily.
3. Check whether expert/prefix cache hit rate has dropped.
4. Report long prompts and short conversations separately; do not mix them into one tok/s.

## Default service is wrong after a switch

A temporary switch and the boot default are two different things. The switch script is responsible only for this start; after reboot, the enabled unit still decides. After changing the default, check both `is-enabled` and `is-active`.

## Tuning methods

These are methods, not a recipe for any one machine. Remeasure every item on your own hardware, model, and load.

## Speculative decoding

Applies when: single-stream decode is limited by weight reads, and a usable drafter is available.

Calculate first, then tune:

```
S ≈ A / (1/TE + d)
```

- `A`: average accept length
- `TE`: verification efficiency relative to the baseline
- `d`: draft cost relative to one ordinary forward pass

If `A` is not large enough, a longer draft will be slower. Accept rate varies with content: structured text or code is usually higher; free text is lower. When comparing two engines, report both tok/s and accepts per step.

Lossy verification is off by default; after turning it on, run a separate quality gate.

## Small VRAM and expert cache

When a MoE or large model does not have enough VRAM, prefer keeping hot experts or hot weights on the device and putting cold data in host memory.

List the bill first: resident weights + expert cache + KV + workspace + runtime headroom. A larger cache is not always better; crowding out KV or workspace slows things down or causes OOM.

Under short prompts and high concurrency, host tiering may become slower; measure those cases separately.

## KV precision and long context

As context grows, KV often hits the VRAM wall first. Lowering KV precision or placing part of the KV in host memory can buy capacity.

The usual costs are:

- Prefill may become slower
- Short prompts may not benefit
- Quality needs a paired check

Do not write “how much VRAM was saved” directly as “how much faster it became”.

## Prefill

When prefill is slow, try in this order:

1. Confirm that a reusable prefix is not being recomputed
2. Adjust chunk or the equivalent batch size
3. Check whether the prefill precision or dedicated kernel switch actually took effect
4. Check whether the power wall and clocks are limited
5. Only then consider changing kernels

Confirm VRAM before increasing chunk. Being able to start at one step does not mean the next larger step can also start.

## Session reuse and restore

When a long session is opened repeatedly, prefer reusing an already computed prefix, or writing the whole state to disk and restoring it. This shortens cold start; it does not raise steady-state per-token speed.

Before restore, verify that the model, quantization, context, and prefix match; if they do not, fall back to a cold start.

## Measurement conventions

- Report decode, prefill, and TTFT separately
- Report cold start and cache hits separately
- Report thinking on and off separately
- Do not compare numbers from different contexts, quantizations, or concurrency levels directly
- Numbers from other environments are reference only; acceptance is based on remeasurement on this machine

## Anti-patterns

- Changing parameters without a baseline
- Changing several items at once, so the result cannot be attributed
- Comparing absolute values across days
- Declaring a gain when the configuration did not take effect
- Using a microbenchmark in place of end-to-end measurement
- Treating scores from another GPU or another engine as your own acceptance line
- Giving up the rollback path for a larger window or more speed

## Built-in engine tools

These are the measurement, sweep, and calibration entry points that ship with the inference engine installed on this machine. Confirm that the currently installed version actually provides the command before running it. Do not assume every install has the same set of entry points. Replace numbers, paths, ports, and model names with your own placeholders.

Before tuning, stop the service occupying the same GPU, or confirm that the tool unloads the model itself. Put keys only in environment variables; do not write them into command text.

## How to confirm which entry points this machine has

```bash
"${ENGINE_CLI}" --help
"${ENGINE_CLI}" tune --help
"${ENGINE_CLI}" bench --help
"${ENGINE_BIN}" --help
```

`${ENGINE_CLI}` is the control-plane command; `${ENGINE_BIN}` is the engine binary. If a subcommand is not in the help, do not assume it exists.

## `${ENGINE_CLI} tune auto`

Purpose: run interleaved single-variable measurements on the current configuration, keep only gains that exceed the noise, and save the result as a preset. If the current settings are already fastest, change nothing.

```bash
# 先看会试什么、大约多久，不启动测量
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --plan

# 快速模式；thorough 更久，确认轮次更多
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode quick --use chat
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode thorough --use coding

# 按并发负载评判；只测不存
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --concurrency "${N}" --no-save
```

Common switches:

- `--goal speed|room|room:${MIB}`: chase speed, or leave VRAM free
- `--leave-ram ${PERCENT}`: leave system memory free
- `--allow-small-differences`: allow items whose answers may differ slightly
- `--allow-not-repeatable`: allow items that are not fully repeatable from run to run
- `--time ${MINUTES}`: limit duration
- `--output json`: for scripts to read

`${TUNE_TARGET}` can be an installed model name, a saved profile, or a runtime configuration JSON.

## `${ENGINE_CLI} tune report`

Purpose: read the ledger of the last `tune auto`: why each item was selected or rejected, and what the noise threshold was.

```bash
"${ENGINE_CLI}" tune report
"${ENGINE_CLI}" tune report --output json
```

## `${ENGINE_CLI} presets`

Purpose: manage presets saved by `tune auto`. At startup they are overlaid onto the runtime configuration.

```bash
"${ENGINE_CLI}" presets list
"${ENGINE_CLI}" presets status "${TUNE_TARGET}"
"${ENGINE_CLI}" presets effective "${TUNE_TARGET}"
"${ENGINE_CLI}" presets apply "${PRESET_NAME}"
"${ENGINE_CLI}" presets recheck "${PRESET_NAME}" "${TUNE_TARGET}"
"${ENGINE_CLI}" presets undo "${PRESET_NAME}"
"${ENGINE_CLI}" presets off "${TUNE_TARGET}"
```

`effective` shows “the values this start will actually run”, not the values the configuration file intends to write. `recheck` is a short check used to confirm whether the preset is still as fast.

## `${ENGINE_CLI} launch --tune`

Purpose: run quick or thorough tuning as part of a guided start.

```bash
"${ENGINE_CLI}" launch --model "${MODEL_NAME}" --tune quick --no-tui
"${ENGINE_CLI}" launch --preset "${PRESET_NAME}" --retune --no-tui
```

`--tune skip` means do not tune this time.

## `${ENGINE_CLI} tune plan` / `tune run`

Purpose: run a bounded sweep over the engine’s own switches. `plan` only explains what will be searched and why something is not searched; `run` measures the baseline and candidates and writes a report.

```bash
"${ENGINE_CLI}" tune plan \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation

"${ENGINE_CLI}" tune run \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation --mode protocol \
  --prompt-tokens "${PROMPT_TOKENS}" --max-new "${MAX_NEW}"
```

`--objective` can be `generation`, `prefill`, or `latency`. `--mode api` uses the real HTTP API to confirm what the user actually waits for; `--mode protocol` is cheaper and suited to sweeping candidates. `--hold` can pin one dimension so it is not searched.

## `${ENGINE_CLI} tune apply` / `tune rollback`

Purpose: write configuration only after reviewing the sweep report; `rollback` restores the configuration from before the apply.

```bash
"${ENGINE_CLI}" tune status "${JOB_ID}"
"${ENGINE_CLI}" tune apply "${JOB_ID}" --config "${CONFIG_JSON}" --model-path "${MODEL_PATH}"
"${ENGINE_CLI}" tune rollback "${APPLICATION_ID}"
```

If there was no review, the identity does not match, or the sweep is incomplete, apply should refuse to write.

## `${ENGINE_CLI} engine calibrate`

Purpose: run a read-only precheck, decode sweep, review, apply, and rollback on a profile.

```bash
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --plan
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --measure --out "${REPORT_JSON}" --exclusive
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --review-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --apply-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --rollback-result "${REPORT_JSON}"
```

`--exclusive` means every model instance on these devices has already been stopped.

## `tools/calibrate.py` in the install directory

Purpose: measure settings that depend more on the machine than on the model itself, such as link share, draft confidence floor, CPU expert thread count, and expert-cache adaptation cadence. It only prints suggestions; the caller decides whether to write them.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/calibrate.py" "${CONFIG_JSON}"
```

It wants a runtime configuration JSON path, and it has no `--help`.

## `${ENGINE_CLI} bench run`

Purpose: run a reviewable benchmark under a fixed protocol or a serving suite, and leave JSON evidence.

```bash
# 标准套件：可对已存 profile，或对已经在跑的服务
"${ENGINE_CLI}" bench run --profile "${PROFILE}" --track custom
"${ENGINE_CLI}" bench run --url "http://${HOST}:${PORT}" --no-start

# 自己对比用的 serving 套件
"${ENGINE_CLI}" bench run --url "http://${HOST}:${PORT}" \
  --suite serving-smoke --concurrency "${N}" --out "${OUT_DIR}"

"${ENGINE_CLI}" bench report "${RESULT_DIR}"
"${ENGINE_CLI}" bench compare "${BASELINE_DIR}" "${CANDIDATE_DIR}"
```

The standard suite and the serving suite use different conventions; do not mix their numbers. Before sharing results, read them and confirm that hostnames and keys have been replaced.

## Quick benchmark script in the install directory

Purpose: a quick speed check. It uses the real HTTP API and covers short conversations, medium-to-long prompts, and multi-turn sessions; concurrency and longer prompts are optional. It is not a standard protocol benchmark. Use the script file name from this machine’s `tools/` directory.

```bash
"${PYTHON}" "${QUICK_BENCH_PY}" --url "http://${HOST}:${PORT}"
"${PYTHON}" "${QUICK_BENCH_PY}" --config "${CONFIG_JSON}" --clients "${N}" --long
"${PYTHON}" "${QUICK_BENCH_PY}" --compare "${OLDER_RESULT_DIR}"
```

Put the key in an environment variable; do not write the real key into a shareable command record.

## `tools/ab_engine.py` in the install directory

Purpose: interleave several parameter arms under the same configuration.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/ab_engine.py" "${CONFIG_JSON}" "${ARM_A}" "${ARM_B}" --rounds "${ROUNDS}"
```

## `tools/serve_load.py` in the install directory

Purpose: send a concurrent burst to a running service and look at total throughput and latency.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/serve_load.py" "http://${HOST}:${PORT}" --clients "${N}" --rounds "${ROUNDS}"
```

The server needs batch slots enabled, or these requests will not actually decode together.

## Engine `--gpu-only-full` / `--gpu-stages` / `--stats`

Purpose: see the GPU floor for a single token and the per-stage time. `--stage-timing` reports only kernel-count share, not a time profile.

```bash
"${ENGINE_BIN}" --help
# 测量类开关以该引擎 --help 为准；跑完应退出，不要和在线服务抢同一张卡
```

## Another engine’s `--profile` / `--profile-ops` / `--bench-batch`

Purpose: run an operator or whole-pass profile, and a batch-size sweep, on an engine binary that supports these switches.

```bash
"${ENGINE_BIN_ALT}" --help
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --profile
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --bench-batch "${N}"
```

## `${ENGINE_CLI} topo`

Purpose: measure each GPU’s compute, VRAM, and links, plus inter-GPU bandwidth and latency. It does not load a model and does not change settings.

```bash
"${ENGINE_CLI}" topo
"${ENGINE_CLI}" topo --json
"${ENGINE_CLI}" topo --no-measure
```

## `${ENGINE_CLI} doctor` / `status` / `monitor`

Purpose: read-only checks of components, live telemetry, and request activity.

```bash
"${ENGINE_CLI}" doctor --live
"${ENGINE_CLI}" status --url "http://${HOST}:${PORT}" --output json
"${ENGINE_CLI}" monitor --url "http://${HOST}:${PORT}" --once
```

A remote address usually requires HTTPS. Put credentials in an environment variable and point `--credential-env` at it.

## Usage discipline

1. Run `--plan` or a read-only probe first, then actually measure.
2. Do not mix other GPU load during measurement.
3. Auto-tuning results still need to be retested on your own load; presets from another machine cannot be used as acceptance.
4. Do not automatically turn on lossy items, or items whose answers may change.
5. Whether a setting took effect is decided only by the startup log, process arguments, and `presets effective`.
6. On failure, return to the previous configuration that could start, or use `presets undo`.

## Engine feature parameters

The tunable parameters below are grouped by purpose. Switch names are not identical across engine binaries; look at that engine’s `--help` before changing, and look at the startup log after changing. Do not copy concrete numbers from any one machine and treat them as the target.

Change only one class at a time. Before increasing context, chunk, concurrency, or cache, check remaining VRAM and memory.

## Context and KV

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--max-context` / `--ctx` / `--capacity` | Token limit the model can remember at once | A larger window grows KV and part of the workspace together |
| `--kv` | KV storage format, such as higher precision, 8-bit, 4-bit, or a mixed format | Saves VRAM; may change speed and quality, so measure separately |
| `--kv-swa` | KV format for the sliding-window attention path | Affects only the matching layers; do not treat it as the main KV |
| `--kv-resident` | KV units kept in VRAM per layer; the rest may go to host memory | Below the current context, decode may slow down noticeably |
| `--kv-grow` | KV occupies VRAM only for the length actually used | Saved VRAM usually returns to the expert cache |
| `--kv-spill-dir` | Directory where KV is written to disk | Confirm disk space and the restore path first |
| `--rope-scaling` and related yarn switches | Extend context beyond the training length | Remeasure both quality and speed |

For long context, compute the KV bill first, then decide on precision, residency, or a shorter window.

## Prefill and batch size

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--prefill` / `--prefill-chunk` | Prompt tokens read in one pass | Larger usually speeds up long prompts but uses more VRAM; being able to start at one step does not mean the next larger step can also start |
| `--prefill auto` | Choose chunk automatically from the buffer that can currently be borrowed | Still constrained by VRAM and the expert cache |
| `--prefill-pipe` | On multi-GPU layer split, let stages read the prompt at the same time | A wrong ratio slows things down; measure on this machine |
| `--prefill-yield-tokens` | Granularity of interleaving prompt reads with decode during batching | Meaningful only for concurrent serving |
| `--prefill-fp8` | Whether the prompt path uses lower precision | May change numerics; run a quality gate |
| `--short-read` | Route very short new text through the decode window | Look at short requests and long prompts separately |

When prefill is slow, first confirm that a reusable prefix is not being recomputed, then change chunk and precision.

## Concurrency, batching, and scheduling

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--batch` / `--slots` / `--parallel` | Number of requests decoding at the same time | Each extra stream needs extra KV and workspace; some drafters limit concurrency |
| `--batch-mtp` | Also run draft verification in each batch slot | Needs draft layers and extra VRAM |
| `--batch-groups` | Split slots into several pipeline groups on multi-GPU layer split | Consider only for layered deployment |
| `--pipeline-windows` | Overlap verification windows across GPUs | Default policy varies by backend; trust the log |
| Server `--max-queue` / `--queue-timeout` | Queue length and wait limit | Under overload, look at the queue before blaming the model itself |
| `--prefill-yield-tokens` | Yield to slots that are decoding when a long prompt is inserted | Affects TTFT and decode jitter under concurrency |

Judge concurrency gains by aggregate throughput and tail latency, not by single-stream tok/s alone.

## Expert cache and host tiering

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--expert-cache` | Number of experts kept resident in VRAM, or `auto` | Too small slows down; too large may crowd out KV |
| `--expert-cache-per-layer` | Per-layer cache slots instead of first-come, first-served | Hit distribution is usually more reasonable at the same slot count |
| `--expert-profile` | Fill the cache from a precomputed hot-expert table | The table must match the current model and quantization |
| `--adapt-every` / `--adapt-swaps` / `--adapt-decay` | How often the cache is adjusted, how many swaps each time, and how fast old heat decays | Turning adaptation off may slow things down noticeably; swapping too often is not necessarily better |
| `--adapt-async` | Run adaptive swaps between verification windows | May no longer be repeatable run to run |
| `--pcie-frac` | What share of missed experts go over the bus to be computed on the GPU | If the link is slow or the CPU is fast, too high a share is slower |
| `--resident-experts` / `--mmap-experts` | Expert residency or mapping policy on low-memory machines | Cold and hot paths differ; measure them separately |
| `--ram-keep-gib` | Memory left for the system | Too little pushes the machine into swapping |
| `--cpu-ffn` / `--host-selector` | Move part of the compute to the CPU | May buy a larger chunk, but decode or prefill may slow down |

List the bill first: resident weights + expert cache + KV + workspace + headroom.

## Speculative decoding and drafts

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--draft` / `--drafting` | Draft source: built-in multi-layer prediction, an external draft model, or off | Turning it off saves VRAM; decode is usually slower |
| `--spec` / `--draft-k` | How many tokens to guess in each verification window | A larger window is not always better; if accept length is not enough, it becomes slower |
| `--spec-min-p` / `--draft-conf` | How confident a draft must be before the window is lengthened | Should be calibrated on this machine; do not copy from another machine |
| `--mtp` | Whether to load multi-layer prediction drafts | Can be turned off when VRAM or memory is tight |
| `--suffix-draft` / `--suffix` | Look up reusable suffixes from text that has already appeared | Repeat-edit workloads are more likely to benefit |
| `--lookup-chain` | Attach a lookup draft after the draft | Off by default; measure separately after turning it on |
| `--spec-long-ctx` | Use a shorter draft window when the prompt is very long | Report long context and short conversations separately |

Accept rate varies with content. When comparing, report both tok/s and accepts per step.

## CPU pool and thread placement

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--pool-workers` | CPU expert thread count | Going above the count the engine itself chose is often slower |
| `--pool-affinity` | Bind threads to all cores, performance cores, or auto | On big.LITTLE machines, a wrong bind slows the whole window |
| `--pool-cores` | Pin workers to specified logical processors | Experimental; off by default |
| `--host-core` | Place the control thread on the first or last physical core | Moves only thread placement, to avoid interrupt clustering |
| `--aux-cpus` | Which cores auxiliary threads use | Do not compete with workers for the same physical core |

These parameters usually do not change the answer, but they do change speed. On mixed CPUs, measure on this machine in particular.

## VRAM reserve and elasticity

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--vram-reserve-mib` | VRAM left for other programs, graphs, and the output head | Too little makes it easy for the desktop or other processes to exhaust VRAM after start |
| `--vram-elastic` | Return part of the VRAM between requests | Needs server-side support |
| `--gpu` / `--gpus` / `--gpu-roles` | Which GPUs to use, and which are primary or auxiliary | On multi-GPU, look at topology first, then decide layer split or expert split |
| `--split-engine` | Whether to enable the cross-GPU split engine | If unsupported, the startup log will explain why |

## Session reuse and prompt cache

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--prompt-cache` | How many session checkpoints to keep between requests | Optimizes reopening, not steady-state per-token speed |
| `--prompt-cache-every` | Store another checkpoint every N tokens of a long prompt | Too dense uses memory; too sparse recomputes more on rollback |
| `--prompt-cache-spread` | Checkpoints denser near the end of the session | Fits clients that often rewrite the most recent history |
| `--conversation-cache-mib` / `--conversation-cache-slots` | Memory budget and slot count for parked sessions | Short requests may crowd out slots for long sessions |
| `--conversation-cache-min-tokens` | How long a session must be before it is parked | Avoids short requests occupying slots |

Before restore, check that the model, quantization, and context match.

## Vision and multimodal

| Parameter | Role | What to watch when adjusting |
|---|---|---|
| `--vision` / `--vision-mode` | Whether to read images, and whether the encoder is on CPU or GPU | The vision module uses VRAM and may force a smaller chunk or context |
| `--mmproj` / `--mmproj-ram` | Projection weight path, and whether to keep it in memory | After changing placement, remeasure startup VRAM |

## Lossy switches or switches that change the answer

These should stay off by default; after turning them on, run a separate quality gate:

- Skipping rarely used experts or the routing tail
- Faster long-prompt approximations that do not guarantee bitwise identity
- Cache policies that change placement and may therefore flip close candidate tokens
- Fast kernel sets prepared for speed

Auto-tuning tries some of these only when explicitly allowed.

## How to change, and how to confirm

```bash
# 看该引擎实际接受哪些开关
"${ENGINE_BIN}" --help

# 看启动后真正生效的参数
# 以进程命令行、启动日志和 /metrics 为准
```

If the service is launched from a runtime configuration JSON, change the matching fields in the JSON, restart, then check the log. The control plane’s `launch --set KEY=VALUE` can change environment switches in the advanced table; the exact key names follow that version’s help.

Whether a parameter took effect is not decided by “the value you intended to set”.

## Notes

- Change only one variable at a time, and keep a backup of the original configuration.
- Large-file downloads must show progress and use a resumable method; a sparse temporary file cannot be treated as a completed prefix.
- When stopping a download or test process, operate by PID, to avoid a broad match killing the current session.
- Whether a configuration took effect is decided only by the startup log, process arguments, and `/metrics`, not by “the value you intended to set”.
- Write differences inside the noise range as “not proven”; do not write them as an improvement or as equivalent.
- Lossy optimizations stay off by default, and run a separate quality gate.

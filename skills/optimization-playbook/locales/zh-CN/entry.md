---
name: optimization-playbook
description: 通用推理服务调优手册。覆盖基线冻结、瓶颈分类、单变量实验、服务切换、下载与启动排查，以及引擎自带调参、基准、参数扫描和可调特性参数。当用户要部署或优化本地推理服务、提升 decode/prefill、排查 API/显存/上下文问题，或开始系统性调优时使用。
---

# 优化手册

任何人都可以在自己的机器上按本 skill 开始调优。先核对现场，再改一项；数字必须在本机重测。

按这个顺序查阅：

1. 调优流程
2. 开始前先看现场
3. 命令模板
4. 服务切换原则
5. 排查
6. 调优方法
7. 引擎自带工具
8. 引擎特性参数
9. 注意事项

## 何时用 / 不适用

- **用**：本地或局域网推理服务的部署、重启、模型切换；decode / prefill / TTFT / 显存优化；API 不通、上下文超限、下载中断等排查；调用引擎自带的调参、基准和扫描工具。
- **不适用**：训练或微调；把其他环境的跑分直接当成自己机器的目标；在未记录基线前连续改多个参数。

## 使用说明

1. 把本文件放到 Agent 能读到的位置，或解压 zip / `.skill` 后读取其中的 `SKILL.md`。
2. 按任务查阅本文件对应主题：调优流程、命令模板、排查、调优方法、引擎自带工具、引擎特性参数。
3. 所有命令里的主机、路径、端口、模型名、密钥都用占位符，运行前换成自己的值。
4. 密钥、密码、token 只放环境变量或本机密钥文件，不写进 skill、日志摘录或聊天回复。

## 调优流程

复制并跟踪：

```
- [ ] 1. 记录现场：引擎版本、模型与量化、上下文、KV、投机、功耗、驱动、并发、冷/暖
- [ ] 2. 冻结基线：同一负载至少重复测量，得到噪声范围
- [ ] 3. 分类瓶颈：单流 decode、并发、prefill/TTFT、显存墙、启动恢复
- [ ] 4. 选杠杆：配置 → 调度 → 内存/量化 → 内核
- [ ] 5. 单变量 A/B：同会话交错，保留回滚路径
- [ ] 6. 过门：正确性/质量不掉，收益超出噪声
- [ ] 7. 写回：生效参数以启动日志和实际产物为准
```

## 1. 冻结基线

记录这些字段，缺一项就先补齐再改：

- 引擎与组件版本
- 模型、量化、权重路径是否完整
- 上下文上限、KV 精度与驻留策略
- 投机/草稿配置
- prefill chunk 或等价批大小
- GPU 型号档位、驱动、功耗上限、是否有桌面或其他进程占显存
- 系统内存、磁盘是否为模型与 spill 所在盘
- 负载：prompt 长度、输出长度、冷/暖、并发、是否思考、语料类型

基线至少包含：

| 指标 | 口径 |
|---|---|
| decode tok/s | 固定输出长度，丢掉首次冷启动 |
| prefill tok/s / TTFT | `reused=0` 的冷提示 |
| 峰值显存 | 注明整卡还是进程 |
| 质量 | 任务集或固定提示的配对比较 |

同配置重复测量，得到噪声范围。后面任何“提升”都要超出这个范围。

## 2. 分类瓶颈

| 负载 | 先看什么 |
|---|---|
| 单流 decode | 权重带宽、专家命中、草稿接受长度、每 token 启动开销 |
| 并发 | 聚合吞吐是否随路数上升，调度和图重放是否空等 |
| prefill / TTFT | chunk、注意力与反量化开销、是否在重算已有前缀 |
| 显存墙 | 权重 + KV + workspace + 缓存是否顶满 |
| 启动 / 恢复 | 冷 prefill 时间 vs 加载缓存时间 |

先处理占比大、风险低的项。

## 3. 杠杆顺序

1. **配置**：上下文、chunk、投机窗口、缓存容量、思考开关、功耗上限
2. **调度与运行时**：批处理、图捕获、等待隐藏
3. **数据与内存**：量化、KV 分层、专家缓存、会话 spill
4. **内核**：只有上层榨干且有逐位或质量判据时再动

若本机引擎提供自动调参或校准，先用 `--plan` 看候选，再测量；结果仍要按本流程复测。程序见「引擎自带工具」，参数见「引擎特性参数」。

预期收益小于噪声，就不立项。

## 4. 实验纪律

- 同会话、交错对比
- 每臂重置状态，测量期间不要混入其他负载
- 端到端至少重复多次，报告中位数和波动
- 改完用启动日志核对参数真的生效
- 失败立即回滚到基线配置

## 5. 验收

- 性能收益超出噪声
- 无损项输出一致；有损项质量不明显回退
- 服务仍可启动，接口返回成功
- 文档写清适用条件与回滚方法

连续两轮没有显著收益，就停这个方向，换下一个占比更大的瓶颈。

## 开始前先看现场

```bash
# 服务与 GPU
systemctl is-active <service-a> <service-b>
nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader

# OpenAI 兼容接口
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"
```

确认：哪个服务在跑、模型 `id`、`context_length`、显存余量、功耗上限。客户端填写的模型名必须等于服务端 `id`，不要填权重文件名。

## 命令模板

把 `${...}` 换成自己的值。不要把密码写进命令历史可分享的文本；优先用密钥登录或环境变量。

## 连接与现场

```bash
ssh "${SSH_USER}@${HOST}" 'hostname; nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader; free -h'
ssh "${SSH_USER}@${HOST}" 'systemctl is-active <service>; systemctl is-enabled <service>; ss -lntp | grep "${PORT}"'
```

## 读配置与日志

```bash
ssh "${SSH_USER}@${HOST}" 'systemctl cat <service>'
ssh "${SSH_USER}@${HOST}" 'python3 -m json.tool "${CONFIG_JSON}"'
ssh "${SSH_USER}@${HOST}" 'tail -n 80 "${LOG_FILE}"'
```

读 JSON 时先去掉密钥字段再展示。

## 启停与切换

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

开机默认：

```bash
sudo systemctl enable <default-service>
sudo systemctl disable <standby-service>
```

## API 验收

```bash
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"

curl -sS "http://${HOST}:${PORT}/v1/chat/completions" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"model":"'"${MODEL_ID}"'","messages":[{"role":"user","content":"ping"}],"max_tokens":32}'
```

错误 key 应失败；正确 key 应返回 200，且 `model` 等于服务端 id。

## 下载权重

```bash
# 进度可见、可续传
curl -C - -L --fail --retry 8 --retry-all-errors \
  -o "${MODEL_DIR}/${WEIGHT_FILE}" \
  "${DOWNLOAD_URL}"

# 完成后核对大小
stat -c%s "${MODEL_DIR}/${WEIGHT_FILE}"
```

若下载器会生成稀疏临时文件，先确认已下载的是连续前缀，再决定能否续传。

## 单变量修改

```bash
cp "${CONFIG_JSON}" "${CONFIG_JSON}.bak"
# 只改一个字段，例如上下文、chunk 或某个环境开关
sudo systemctl restart <service>
# 用日志和 /metrics 确认新值已生效，再测基线同一负载
```

## 功耗与主机状态

```bash
nvidia-smi --query-gpu=power.limit,power.draw,clocks.sm --format=csv
# 仅在用户明确要求时调整
sudo nvidia-smi -pl "${POWER_LIMIT_W}"
```

调整后复测同一条基线负载，并确认服务仍返回成功。

## 引擎自带调优入口

把 `${ENGINE_CLI}`、`${ENGINE_BIN}`、`${CONTROL_DIR}` 换成本机实际路径。先 `--help`，没有的子命令不要调用。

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

完整说明见「引擎自带工具」。参数含义见「引擎特性参数」。

## 服务切换原则

同一张 GPU、同一个端口上，通常只能跑一套推理服务。

1. 停当前服务。
2. 等待显存降到空闲阈值。
3. 启动目标服务。
4. 轮询 `/v1/models` 直到成功。
5. 若要改开机默认，再改 enable/disable；临时切换不要改自启，除非用户明确要求。

命令见上文「命令模板」。

## 排查

1. 进程是否在、端口是否监听、是否只绑了本机回环。
2. API key 是否与服务端一致；错误 key 应返回 401。
3. 模型 id 是否匹配。
4. 请求是否超过上下文；多数引擎不会自动截断。
5. 日志里是否有 OOM、下载中断、代理或 DNS 异常。
6. 反向代理或隧道的 Host 是否在允许列表中。

按现象查，不要先改参数。

## 服务连不上

1. 进程是否存在，端口是否在听。
2. 监听地址是 `0.0.0.0` 还是只绑了 `127.0.0.1`。局域网访问失败时，优先查这一项。
3. 本机防火墙、反向代理、隧道是否转到了正确端口。
4. 请求 Host 是否在服务允许列表中；隧道域名不在列表里时常见 403。

## 401 / 密钥不生效

1. 客户端 key 与服务端配置是否一致。
2. 重启后是否仍读到旧配置或旧环境变量。
3. 自动生成的新 key 是否覆盖了客户端正在用的旧 key。
4. 先用正确 key 和错误 key 各测一次，再改配置。

## 404 / 模型未找到

客户端模型名必须等于 `/v1/models` 返回的 `id`。权重文件名、展示名、量化后缀都可能和服务端 id 不同。服务本身可能是正常的。

## 400 / 上下文超限

请求 token 数加上预留生成长度超过窗口时，引擎可能直接拒绝，而不是截断。处理：缩短会话、新开对话，或在显存允许时提高上下文上限后重测速度与显存。

## 启动失败或 OOM

1. 先停掉占用同一张 GPU 的其他服务，确认显存已释放。
2. 降低上下文、chunk、并发或视觉模块占用，再启动。
3. 加大 chunk 或上下文前，先看空闲显存；能启动不等于稳态请求不会 OOM。
4. 失败后回到上一份可启动配置。

## 下载慢、中断、假完成

1. 查代理、DNS、镜像源是否可达。
2. 用支持 Range 的方式续传，并核对目标字节数。
3. 稀疏文件的“逻辑大小”可能远大于真实已下载前缀，不能据此续传。
4. 下载过程要能看到进度；完成后校验大小，再启动服务。

## 速度突然变差

1. 确认当前模型、上下文、chunk、投机、功耗与基线一致。
2. 看是否在跑测试中途配置，网页或接口显示的窗口可能已被临时改掉。
3. 看专家/前缀缓存命中是否下降。
4. 长提示和短对话分开报，不要混成一个 tok/s。

## 切换后默认服务不对

临时切换和开机默认是两件事。切换脚本只负责当前这次启动；重启后仍由 enable 的 unit 决定。改默认后要同时检查 `is-enabled` 和 `is-active`。

## 调优方法

这些是方法，不是某台机器的配方。每条都要在自己的硬件、模型和负载上重测。

## 投机解码

适用：单流 decode 受权重读取限制，且有可用草稿器。

先算再调：

```
S ≈ A / (1/TE + d)
```

- `A`：平均接受长度
- `TE`：相对基线的验证效率
- `d`：草稿成本相对一次普通前向

若 `A` 不够大，加长草稿会更慢。接受率随内容变化：结构化或代码通常更高，自由文本更低。比较两个引擎时，同时报 tok/s 和每步接受数。

有损验证默认关闭，开启后必须单独做质量门。

## 小显存与专家缓存

MoE 或大模型在显存不够时，优先让热专家或热权重留在设备上，冷数据放主机内存。

先列账单：常驻权重 + 专家缓存 + KV + workspace + 运行时余量。缓存不是越大越好，挤掉 KV 或 workspace 会掉速甚至 OOM。

短提示、高并发下，主机分层可能变慢，要分开测。

## KV 精度与长上下文

上下文变长时，KV 往往先撞显存墙。降低 KV 精度或把部分 KV 放到主机内存，可以换容量。

代价通常是：

- prefill 可能变慢
- 短提示不一定受益
- 质量需要配对检查

不要把“省了多少显存”直接写成“快了多少”。

## Prefill

Prefill 慢时按这个顺序试：

1. 确认没有在重算本可复用的前缀
2. 调整 chunk 或等价批大小
3. 检查预填精度或专用内核开关是否真的生效
4. 看功耗墙和频率是否被限制
5. 最后才考虑改内核

加大 chunk 前先确认显存。某一档能启动，不代表再大一档也能启动。

## 会话复用与恢复

长会话反复打开时，优先复用已计算前缀，或把整段状态落盘后恢复。这能缩短冷启动，不提高稳态每 token 速度。

恢复前校验模型、量化、上下文和前缀是否一致；不一致就回退到冷启动。

## 测量口径

- decode、prefill、TTFT 分开报
- 冷启动与缓存命中分开报
- 思考开/关分开报
- 不同上下文、不同量化、不同并发的数字不直接对比
- 其他环境的数字只作参考，验收以本机重测为准

## 反模式

- 没基线就改参数
- 一次改多项，无法归因
- 跨天绝对值对比
- 配置没生效却宣布收益
- 用微基准代替端到端
- 把其他显卡或其他引擎的跑分当成自己的验收线
- 为了窗口或速度牺牲回滚路径

## 引擎自带工具

这些是本机已安装推理引擎自带的测量、扫描和校准入口。先确认当前安装版本真的提供该命令，再运行。不要假设每个安装都有同一套入口。数值、路径、端口、模型名一律换成自己的占位符。

调优前先停掉占用同一张 GPU 的服务，或确认该工具会自己卸载模型。密钥只放环境变量，不要写进命令文本。

## 怎么确认本机有哪些入口

```bash
"${ENGINE_CLI}" --help
"${ENGINE_CLI}" tune --help
"${ENGINE_CLI}" bench --help
"${ENGINE_BIN}" --help
```

`${ENGINE_CLI}` 是控制端命令，`${ENGINE_BIN}` 是引擎二进制。帮助里没有的子命令，就不要假设它存在。

## `${ENGINE_CLI} tune auto`

用途：在当前配置上做单变量交错测量，只保留超出噪声的收益，并把结果存成预设。当前设置已经最快时，什么都不改。

```bash
# 先看会试什么、大约多久，不启动测量
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --plan

# 快速模式；thorough 更久，确认轮次更多
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode quick --use chat
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode thorough --use coding

# 按并发负载评判；只测不存
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --concurrency "${N}" --no-save
```

常用开关：

- `--goal speed|room|room:${MIB}`：追速度，或给显存留空
- `--leave-ram ${PERCENT}`：给系统内存留空
- `--allow-small-differences`：允许答案可能略有差别的项
- `--allow-not-repeatable`：允许跑与跑之间不完全可重复的项
- `--time ${MINUTES}`：限制时长
- `--output json`：给脚本读

`${TUNE_TARGET}` 可以是已安装模型名、已存 profile，或运行配置 JSON。

## `${ENGINE_CLI} tune report`

用途：读出上一次 `tune auto` 的账本：每项为什么入选或落选、噪声门槛是多少。

```bash
"${ENGINE_CLI}" tune report
"${ENGINE_CLI}" tune report --output json
```

## `${ENGINE_CLI} presets`

用途：管理 `tune auto` 存下的预设。启动时会叠到运行配置上。

```bash
"${ENGINE_CLI}" presets list
"${ENGINE_CLI}" presets status "${TUNE_TARGET}"
"${ENGINE_CLI}" presets effective "${TUNE_TARGET}"
"${ENGINE_CLI}" presets apply "${PRESET_NAME}"
"${ENGINE_CLI}" presets recheck "${PRESET_NAME}" "${TUNE_TARGET}"
"${ENGINE_CLI}" presets undo "${PRESET_NAME}"
"${ENGINE_CLI}" presets off "${TUNE_TARGET}"
```

`effective` 看的是“这次启动真正会跑的值”，不是配置文件里打算写的值。`recheck` 是短检查，用来确认预设是否还一样快。

## `${ENGINE_CLI} launch --tune`

用途：引导启动时顺带跑快速或彻底调参。

```bash
"${ENGINE_CLI}" launch --model "${MODEL_NAME}" --tune quick --no-tui
"${ENGINE_CLI}" launch --preset "${PRESET_NAME}" --retune --no-tui
```

`--tune skip` 表示这次不调。

## `${ENGINE_CLI} tune plan` / `tune run`

用途：按引擎自己的开关做有界扫描。`plan` 只说明会搜什么、为什么不搜；`run` 测基线和候选并写出报告。

```bash
"${ENGINE_CLI}" tune plan \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation

"${ENGINE_CLI}" tune run \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation --mode protocol \
  --prompt-tokens "${PROMPT_TOKENS}" --max-new "${MAX_NEW}"
```

`--objective` 可选 `generation`、`prefill`、`latency`。`--mode api` 走真实 HTTP 接口，用来确认用户实际等待；`--mode protocol` 更便宜，适合扫候选。`--hold` 可固定某一维不搜。

## `${ENGINE_CLI} tune apply` / `tune rollback`

用途：审查扫描报告后再写入配置；`rollback` 恢复应用前的配置。

```bash
"${ENGINE_CLI}" tune status "${JOB_ID}"
"${ENGINE_CLI}" tune apply "${JOB_ID}" --config "${CONFIG_JSON}" --model-path "${MODEL_PATH}"
"${ENGINE_CLI}" tune rollback "${APPLICATION_ID}"
```

没有审查、身份对不上、或扫描不完整时，apply 应拒绝写入。

## `${ENGINE_CLI} engine calibrate`

用途：对 profile 做只读预检、decode 扫描、审查、应用和回滚。

```bash
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --plan
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --measure --out "${REPORT_JSON}" --exclusive
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --review-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --apply-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --rollback-result "${REPORT_JSON}"
```

`--exclusive` 表示这些设备上的模型实例都已停下。

## 安装目录里的 `tools/calibrate.py`

用途：测量更依赖机器、而不是模型本身的设置，例如链路份额、草稿置信下限、CPU 专家线程数、专家缓存自适应节奏。只打印建议；是否写入由调用方决定。

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/calibrate.py" "${CONFIG_JSON}"
```

它要的是运行配置 JSON 路径，没有 `--help`。

## `${ENGINE_CLI} bench run`

用途：按固定协议或 serving 套件做可复查的基准，并留下 JSON 证据。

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

标准套件和 serving 套件口径不同，数字不要混比。分享结果前先读一遍，确认主机名和密钥已被替换。

## 安装目录里的快速基准脚本

用途：快速速度检查。走真实 HTTP 接口，覆盖短对话、中长提示、多轮会话；可选并发和更长提示。它不是标准协议基准。脚本文件名以本机 `tools/` 目录为准。

```bash
"${PYTHON}" "${QUICK_BENCH_PY}" --url "http://${HOST}:${PORT}"
"${PYTHON}" "${QUICK_BENCH_PY}" --config "${CONFIG_JSON}" --clients "${N}" --long
"${PYTHON}" "${QUICK_BENCH_PY}" --compare "${OLDER_RESULT_DIR}"
```

密钥用环境变量，不要把真实 key 写进可分享的命令记录。

## 安装目录里的 `tools/ab_engine.py`

用途：同一配置下交错对比若干参数臂。

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/ab_engine.py" "${CONFIG_JSON}" "${ARM_A}" "${ARM_B}" --rounds "${ROUNDS}"
```

## 安装目录里的 `tools/serve_load.py`

用途：对已运行服务打并发突发，看总吞吐和延迟。

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/serve_load.py" "http://${HOST}:${PORT}" --clients "${N}" --rounds "${ROUNDS}"
```

服务端需要打开批处理槽，这些请求才会真正一起 decode。

## 引擎 `--gpu-only-full` / `--gpu-stages` / `--stats`

用途：看单 token 的 GPU 下限和分层耗时。`--stage-timing` 只报内核次数份额，不是时间剖面。

```bash
"${ENGINE_BIN}" --help
# 测量类开关以该引擎 --help 为准；跑完应退出，不要和在线服务抢同一张卡
```

## 另一套引擎的 `--profile` / `--profile-ops` / `--bench-batch`

用途：对支持这些开关的引擎二进制做算子或整段剖面，以及批大小扫描。

```bash
"${ENGINE_BIN_ALT}" --help
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --profile
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --bench-batch "${N}"
```

## `${ENGINE_CLI} topo`

用途：测量各卡算力、显存、链路，以及卡间带宽和延迟。不加载模型，不改设置。

```bash
"${ENGINE_CLI}" topo
"${ENGINE_CLI}" topo --json
"${ENGINE_CLI}" topo --no-measure
```

## `${ENGINE_CLI} doctor` / `status` / `monitor`

用途：只读检查组件、现场遥测和请求活动。

```bash
"${ENGINE_CLI}" doctor --live
"${ENGINE_CLI}" status --url "http://${HOST}:${PORT}" --output json
"${ENGINE_CLI}" monitor --url "http://${HOST}:${PORT}" --once
```

远程地址通常要求 HTTPS。凭证放在环境变量里，用 `--credential-env` 指向它。

## 使用纪律

1. 先 `--plan` 或只读探测，再真正测量。
2. 测量期间不要混入其他 GPU 负载。
3. 自动调参的结果仍要在自己的负载上复测；其他机器的预设不能直接当验收。
4. 有损项、答案可能变化的项，默认不要自动打开。
5. 生效与否只认启动日志、进程参数和 `presets effective`。
6. 失败就回到上一份可启动配置或 `presets undo`。

## 引擎特性参数

下面按用途归纳可调参数。不同引擎二进制的开关名不完全一样，改之前先看该引擎的 `--help`，改之后看启动日志。不要把某一台机器上的具体数字抄过来当目标。

一次只动一类。加大上下文、chunk、并发或缓存前，先看显存和内存余量。

## 上下文与 KV

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--max-context` / `--ctx` / `--capacity` | 一次能记住的 token 上限 | 窗口变大，KV 和部分工作区一起涨 |
| `--kv` | KV 存放格式，例如较高精度、8-bit、4-bit 或混合格式 | 更省显存，可能改变速度和质量，要单独测 |
| `--kv-swa` | 滑动窗口注意力那一路的 KV 格式 | 只影响对应层，不要和主 KV 混为一谈 |
| `--kv-resident` | 每层留在显存里的 KV 单元数，其余可放到主机内存 | 低于当前上下文时，decode 可能明显变慢 |
| `--kv-grow` | KV 按实际用到的长度再占显存 | 省下的显存通常回到专家缓存 |
| `--kv-spill-dir` | KV 落到磁盘的目录 | 先确认磁盘空间和恢复路径 |
| `--rope-scaling` 及相关 yarn 开关 | 把上下文扩到训练长度之外 | 质量和速度都要重测 |

长上下文先算 KV 账单，再决定精度、驻留还是缩短窗口。

## Prefill 与批大小

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--prefill` / `--prefill-chunk` | 一次读入的提示 token 数 | 更大通常加快长提示，但更吃显存；某一档能启动，不代表再大一档也能启动 |
| `--prefill auto` | 按当前可借出的缓冲自动选 chunk | 仍受显存和专家缓存约束 |
| `--prefill-pipe` | 多卡分层时，让各阶段同时读提示 | 比例测错会变慢，应在本机测 |
| `--prefill-yield-tokens` | 批处理时，提示读取与 decode 交错的粒度 | 只在并发服务时有意义 |
| `--prefill-fp8` | 提示路径是否走较低精度 | 可能改数值，要做质量门 |
| `--short-read` | 很短的新文本改走 decode 窗口 | 短请求和长提示要分开看 |

Prefill 慢时，先确认没有在重算可复用前缀，再动 chunk 和精度。

## 并发、批处理与调度

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--batch` / `--slots` / `--parallel` | 同时 decode 的请求路数 | 每多一路都要额外 KV 和工作区；有的草稿器会限制并发 |
| `--batch-mtp` | 每个批处理槽也做一次草稿验证 | 需要草稿层，并额外占显存 |
| `--batch-groups` | 多卡分层时把槽分成几组流水 | 只在分层部署时考虑 |
| `--pipeline-windows` | 多卡时重叠验证窗口 | 默认策略因后端而异，以日志为准 |
| 服务端 `--max-queue` / `--queue-timeout` | 排队长度和等待上限 | 过载时先看排队，再怪模型本身 |
| `--prefill-yield-tokens` | 长提示插入时给正在 decode 的槽让路 | 并发场景下影响 TTFT 和 decode 抖动 |

并发收益看聚合吞吐和尾延迟，不要只看单流 tok/s。

## 专家缓存与主机分层

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--expert-cache` | 显存里常驻的专家数量，或 `auto` | 太小会掉速；太大可能挤掉 KV |
| `--expert-cache-per-layer` | 每层自己的缓存槽，而不是先到先得 | 同样槽数下命中分布通常更合理 |
| `--expert-profile` | 用预先统计的热专家表装填缓存 | 表和当前模型、量化必须匹配 |
| `--adapt-every` / `--adapt-swaps` / `--adapt-decay` | 缓存多久调整一次、每次换多少、旧热度衰减多快 | 关掉自适应可能明显变慢；换得太勤也不一定更好 |
| `--adapt-async` | 自适应交换放到验证窗口之间做 | 可能不再逐次可重复 |
| `--pcie-frac` | 未命中专家里，有多大比例走总线到 GPU 上算 | 链路慢或 CPU 很快时，比例过高会更慢 |
| `--resident-experts` / `--mmap-experts` | 低内存机器上的专家驻留或映射策略 | 冷热路径不同，要分开测 |
| `--ram-keep-gib` | 给系统留出的内存 | 留得太少会把机器推到换页 |
| `--cpu-ffn` / `--host-selector` | 部分计算放到 CPU | 可能换来更大 chunk，但 decode 或 prefill 可能变慢 |

先列账单：常驻权重 + 专家缓存 + KV + workspace + 余量。

## 投机解码与草稿

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--draft` / `--drafting` | 草稿来源：内置多层预测、外部草稿模型，或关闭 | 关掉能省显存，decode 通常变慢 |
| `--spec` / `--draft-k` | 每次验证窗口猜多少 token | 窗口不是越大越好，接受长度不够就会更慢 |
| `--spec-min-p` / `--draft-conf` | 草稿要有多确信才继续加长窗口 | 应由本机校准，不要抄其他机器 |
| `--mtp` | 是否加载多层预测草稿 | 小显存或内存紧张时可关 |
| `--suffix-draft` / `--suffix` | 从已出现文本里查找可复用后缀 | 重复编辑类负载更可能受益 |
| `--lookup-chain` | 在草稿后再接一段查找草稿 | 默认关闭；打开后要单独测 |
| `--spec-long-ctx` | 提示很长时改用更短草稿窗口 | 长上下文和短对话要分开报 |

接受率随内容变。比较时同时报 tok/s 和每步接受数。

## CPU 池与线程放置

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--pool-workers` | CPU 专家线程数 | 超过引擎自己选的数量，常常更慢 |
| `--pool-affinity` | 线程绑到全部核心、性能核或自动 | 大小核机器上绑错会拖慢整窗 |
| `--pool-cores` | 把工人钉在指定逻辑处理器 | 实验项，默认关闭 |
| `--host-core` | 控制线程放在第一个还是最后一个物理核 | 只动线程位置，用来避开中断扎堆 |
| `--aux-cpus` | 辅助线程放哪些核 | 不要和工人抢同一物理核 |

这类参数通常不改答案，但会改速度。混合 CPU 上尤其要本机测。

## 显存预留与弹性

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--vram-reserve-mib` | 给其他程序、图和输出头留出的显存 | 留太少容易启动后被桌面或其他进程挤爆 |
| `--vram-elastic` | 请求之间把部分显存还回去 | 需要服务端配合 |
| `--gpu` / `--gpus` / `--gpu-roles` | 用哪几张卡，以及主卡/辅助卡 | 多卡先看拓扑，再决定分层或专家分流 |
| `--split-engine` | 是否启用跨卡切分引擎 | 不支持时启动日志会说明原因 |

## 会话复用与提示缓存

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--prompt-cache` | 请求之间保留多少会话检查点 | 优化的是再次打开，不是稳态每 token 速度 |
| `--prompt-cache-every` | 长提示每隔多少 token 再存一个点 | 太密占内存，太疏则回退时重算多 |
| `--prompt-cache-spread` | 检查点靠近会话末尾更密 | 适合客户端经常改写最近一段历史 |
| `--conversation-cache-mib` / `--conversation-cache-slots` | 停放会话的内存预算和个数 | 短请求可能挤掉长会话的槽 |
| `--conversation-cache-min-tokens` | 多长的会话才停放 | 避免短请求占槽 |

恢复前核对模型、量化、上下文是否一致。

## 视觉与多模态

| 参数 | 作用 | 调节时注意 |
|---|---|---|
| `--vision` / `--vision-mode` | 是否读图，以及编码器放 CPU 还是 GPU | 视觉模块会占显存，可能逼小 chunk 或上下文 |
| `--mmproj` / `--mmproj-ram` | 投影权重路径，以及是否放内存 | 改放置后要重测启动显存 |

## 有损或会改答案的开关

这类默认应保持关闭，打开后必须单独做质量门：

- 跳过很少用到的专家或路由尾部
- 更快但不保证逐位一致的长提示近似
- 会改变放置、从而可能翻转接近的候选词的缓存策略
- 为速度准备的快速内核集合

自动调参只有在明确允许时才会尝试其中一部分。

## 怎么改、怎么确认

```bash
# 看该引擎实际接受哪些开关
"${ENGINE_BIN}" --help

# 看启动后真正生效的参数
# 以进程命令行、启动日志和 /metrics 为准
```

服务若由运行配置 JSON 拉起，改 JSON 里对应字段后重启，再核对日志。控制端的 `launch --set KEY=VALUE` 可改高级表里的环境开关；具体键名以该版本帮助为准。

参数是否生效，不看“打算改成的值”。

## 注意事项

- 一次只改一个变量，并保留原配置备份。
- 大文件下载要显示进度，并用可续传方式；稀疏临时文件不能当成已完成前缀。
- 停止下载或测试进程时按 PID 操作，避免宽匹配误杀当前会话。
- 配置是否生效只认启动日志、进程参数和 `/metrics`，不认“打算改成的值”。
- 噪声范围内的差异写成“未证明”，不要写成提升或等价。
- 有损优化默认关闭，并单独做质量门。

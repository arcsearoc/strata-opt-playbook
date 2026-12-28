---
name: optimization-playbook
description: 推論サービスの汎用チューニング手順書。ベースラインの固定、ボトルネックの分類、単一変数の実験、サービス切り替え、ダウンロードと起動の切り分けに加え、エンジン内蔵のチューニング、ベンチマーク、パラメータ走査、調整可能な機能パラメータを扱う。ユーザーがローカル推論サービスを配備または最適化したいとき、decode/prefill を上げたいとき、API/VRAM/コンテキストの問題を切り分けたいとき、または体系的なチューニングを始めたいときに使う。
---

# 最適化ハンドブック

この skill を使えば、誰でも自分のマシンでチューニングを始められる。まず現場を確認し、それから一項目だけ変える。数値は必ずこのマシンで測り直す。

次の順で参照する：

1. チューニング手順
2. まず現場を見る
3. コマンドテンプレート
4. サービス切り替えの原則
5. 切り分け
6. チューニング方法
7. エンジン内蔵ツール
8. エンジン機能パラメータ
9. 注意事項

## 使うとき / 使わないとき

- **使う**：ローカルまたは LAN の推論サービスの配備、再起動、モデル切り替え。decode / prefill / TTFT / VRAM の最適化。API 不通、コンテキスト超過、ダウンロード中断などの切り分け。エンジン内蔵のチューニング、ベンチマーク、走査ツールの呼び出し。
- **使わない**：学習やファインチューニング。他環境のスコアを自分のマシンの目標にすること。ベースラインを記録する前に複数のパラメータを続けて変えること。

## 使い方

1. このファイルを Agent が読める場所に置くか、zip / `.skill` を展開して中の `SKILL.md` を読む。
2. 作業に合わせてこのファイルの該当テーマを見る：チューニング手順、コマンドテンプレート、切り分け、チューニング方法、エンジン内蔵ツール、エンジン機能パラメータ。
3. すべてのコマンドのホスト、パス、ポート、モデル名、鍵はプレースホルダである。実行前に自分の値へ置き換える。
4. 鍵、パスワード、トークンは環境変数かローカルの秘密ファイルにだけ置く。skill、ログ抜粋、チャット返信には書かない。

## チューニング手順

コピーして追跡する：

```
- [ ] 1. 记录现场：引擎版本、模型与量化、上下文、KV、投机、功耗、驱动、并发、冷/暖
- [ ] 2. 冻结基线：同一负载至少重复测量，得到噪声范围
- [ ] 3. 分类瓶颈：单流 decode、并发、prefill/TTFT、显存墙、启动恢复
- [ ] 4. 选杠杆：配置 → 调度 → 内存/量化 → 内核
- [ ] 5. 单变量 A/B：同会话交错，保留回滚路径
- [ ] 6. 过门：正确性/质量不掉，收益超出噪声
- [ ] 7. 写回：生效参数以启动日志和实际产物为准
```

## 1. ベースラインを固定する

次の項目を記録する。欠けていれば、何かを変える前に埋める：

- エンジンとコンポーネントのバージョン
- モデル、量子化、重みパスが揃っているか
- コンテキスト上限、KV 精度と常駐方針
- 投機 / ドラフト設定
- prefill chunk または同等のバッチサイズ
- GPU の型番クラス、ドライバ、電力上限、デスクトップや他プロセスが VRAM を使っているか
- システムメモリ、ディスクがモデルと spill の置き場か
- 負荷：prompt 長、出力長、冷/暖、並行、思考の有無、コーパス種別

ベースラインには少なくとも次を含める：

| 指標 | 測り方 |
|---|---|
| decode tok/s | 出力長を固定し、最初のコールドスタートは捨てる |
| prefill tok/s / TTFT | `reused=0` のコールド prompt |
| ピーク VRAM | カード全体かプロセスかを明記する |
| 品質 | タスク集合または固定 prompt の対比較 |

同じ設定を繰り返してノイズ範囲を得る。その後の「向上」はこの範囲を超えなければならない。

## 2. ボトルネックを分類する

| 負荷 | 先に見るもの |
|---|---|
| 単流 decode | 重み帯域、エキスパートヒット、ドラフト受理長、トークンあたりの起動オーバーヘッド |
| 並行 | 集約スループットが路数とともに上がるか、スケジューリングとグラフ再実行が空待ちしていないか |
| prefill / TTFT | chunk、注意と逆量子化のコスト、既存プレフィックスを再計算していないか |
| VRAM の壁 | 重み + KV + workspace + キャッシュが埋まっていないか |
| 起動 / 復元 | コールド prefill 時間 vs キャッシュ読み込み時間 |

割合が大きく、リスクが低い項目から扱う。

## 3. レバーの順序

1. **設定**：コンテキスト、chunk、投機窓、キャッシュ容量、思考スイッチ、電力上限
2. **スケジューリングとランタイム**：バッチ、グラフキャプチャ、待ちの隠蔽
3. **データとメモリ**：量子化、KV 階層、エキスパートキャッシュ、セッション spill
4. **カーネル**：上の層を使い切り、ビット単位または品質の判定があるときだけ動かす

このマシンのエンジンが自動チューニングやキャリブレーションを提供するなら、まず `--plan` で候補を見てから測る。結果はこの手順で再測定する。プログラムは「エンジン内蔵ツール」、パラメータは「エンジン機能パラメータ」を見る。

期待する利益がノイズより小さいなら、その項目は立てない。

## 4. 実験の規律

- 同じセッションで交互に比較する
- 各アームで状態をリセットし、測定中に他の負荷を混ぜない
- エンドツーエンドを少なくとも複数回繰り返し、中央値とばらつきを報告する
- 変更後は起動ログでパラメータが本当に効いたかを確認する
- 失敗したら直ちにベースライン設定へ戻す

## 5. 受け入れ

- 性能の利益がノイズを超える
- 無損失項目は出力が一致する。損失あり項目は品質が明らかに落ちない
- サービスはまだ起動でき、API は成功を返す
- 文書に適用条件とロールバック方法を書く

連続二回で有意な利益がなければ、その方向を止め、次に割合の大きいボトルネックへ移る。

## まず現場を見る

```bash
# 服务与 GPU
systemctl is-active <service-a> <service-b>
nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader

# OpenAI 兼容接口
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"
```

確認する：どのサービスが動いているか、モデルの `id`、`context_length`、VRAM の残り、電力上限。クライアントが入れるモデル名はサーバの `id` と一致しなければならない。重みファイル名を入れてはいけない。

## コマンドテンプレート

`${...}` を自分の値に置き換える。共有しうるコマンド履歴のテキストにパスワードを書かない。鍵ログインか環境変数を優先する。

## 接続して現場を見る

```bash
ssh "${SSH_USER}@${HOST}" 'hostname; nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader; free -h'
ssh "${SSH_USER}@${HOST}" 'systemctl is-active <service>; systemctl is-enabled <service>; ss -lntp | grep "${PORT}"'
```

## 設定とログを読む

```bash
ssh "${SSH_USER}@${HOST}" 'systemctl cat <service>'
ssh "${SSH_USER}@${HOST}" 'python3 -m json.tool "${CONFIG_JSON}"'
ssh "${SSH_USER}@${HOST}" 'tail -n 80 "${LOG_FILE}"'
```

JSON を読むときは、表示する前に秘密フィールドを外す。

## 起動・停止・切り替え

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

起動時の既定：

```bash
sudo systemctl enable <default-service>
sudo systemctl disable <standby-service>
```

## API の受け入れ

```bash
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"

curl -sS "http://${HOST}:${PORT}/v1/chat/completions" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"model":"'"${MODEL_ID}"'","messages":[{"role":"user","content":"ping"}],"max_tokens":32}'
```

誤った鍵は失敗するべきで、正しい鍵は 200 を返し、`model` はサーバの id と一致するべきである。

## 重みをダウンロードする

```bash
# 进度可见、可续传
curl -C - -L --fail --retry 8 --retry-all-errors \
  -o "${MODEL_DIR}/${WEIGHT_FILE}" \
  "${DOWNLOAD_URL}"

# 完成后核对大小
stat -c%s "${MODEL_DIR}/${WEIGHT_FILE}"
```

ダウンローダが疎な一時ファイルを作る場合、まずダウンロード済みが連続したプレフィックスかを確認し、それから再開できるかを決める。

## 単一変数の変更

```bash
cp "${CONFIG_JSON}" "${CONFIG_JSON}.bak"
# 只改一个字段，例如上下文、chunk 或某个环境开关
sudo systemctl restart <service>
# 用日志和 /metrics 确认新值已生效，再测基线同一负载
```

## 電力とホスト状態

```bash
nvidia-smi --query-gpu=power.limit,power.draw,clocks.sm --format=csv
# 仅在用户明确要求时调整
sudo nvidia-smi -pl "${POWER_LIMIT_W}"
```

調整後は同じベースライン負荷を測り直し、サービスがまだ成功を返すことを確認する。

## エンジン内蔵のチューニング入口

`${ENGINE_CLI}`、`${ENGINE_BIN}`、`${CONTROL_DIR}` をこのマシンの実際のパスに置き換える。先に `--help` を実行し、ないサブコマンドは呼ばない。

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

詳細は「エンジン内蔵ツール」。パラメータの意味は「エンジン機能パラメータ」。

## サービス切り替えの原則

同じ GPU、同じポートでは、通常は推論サービスを一つしか動かせない。

1. 現在のサービスを止める。
2. VRAM がアイドル閾値まで下がるのを待つ。
3. 対象サービスを起動する。
4. `/v1/models` が成功するまでポーリングする。
5. 起動時の既定を変えるなら、そのとき enable/disable を変える。一時的な切り替えでは、ユーザーが明示しない限り自動起動を変えない。

コマンドは上の「コマンドテンプレート」を見る。

## 切り分け

1. プロセスがいるか、ポートが待ち受けているか、ループバックだけに束縛されていないか。
2. API 鍵がサーバと一致するか。誤った鍵は 401 を返すべきである。
3. モデル id が一致するか。
4. リクエストがコンテキストを超えていないか。多くのエンジンは自動では切り詰めない。
5. ログに OOM、ダウンロード中断、プロキシや DNS の異常がないか。
6. リバースプロキシやトンネルの Host が許可リストにあるか。

現象から調べ、先にパラメータを変えない。

## サービスに繋がらない

1. プロセスがあるか、ポートが待ち受けているか。
2. 待ち受けアドレスが `0.0.0.0` か、`127.0.0.1` だけか。LAN からのアクセスが失敗するときは、まずこれを見る。
3. ローカルのファイアウォール、リバースプロキシ、トンネルが正しいポートへ転送しているか。
4. リクエストの Host がサービスの許可リストにあるか。リストにないトンネルドメインでは 403 がよく出る。

## 401 / 鍵が効かない

1. クライアントの鍵がサーバ設定と一致するか。
2. 再起動後も古い設定や古い環境変数を読んでいないか。
3. 自動生成された新しい鍵が、クライアントがまだ使っている古い鍵を上書きしていないか。
4. 設定を変える前に、正しい鍵と誤った鍵で一度ずつ試す。

## 404 / モデルが見つからない

クライアントのモデル名は `/v1/models` が返す `id` と一致しなければならない。重みファイル名、表示名、量子化接尾辞はサーバの id と違うことがある。サービス自体は正常なこともある。

## 400 / コンテキスト超過

リクエストのトークン数に予約した生成長を足した値が窓を超えると、エンジンは切り詰めずに拒否することがある。対処：セッションを短くする、新しい対話を開く、または VRAM が許すならコンテキスト上限を上げてから速度と VRAM を測り直す。

## 起動失敗または OOM

1. まず同じ GPU を使っている他のサービスを止め、VRAM が解放されたことを確認する。
2. コンテキスト、chunk、並行、または視覚モジュールの占有を下げてから再起動する。
3. chunk やコンテキストを増やす前に空き VRAM を見る。起動できることは、定常リクエストが OOM しないことを意味しない。
4. 失敗したら、起動できた直前の設定へ戻す。

## ダウンロードが遅い、中断、偽の完了

1. プロキシ、DNS、ミラーに届くかを確認する。
2. Range をサポートする方法で再開し、目標バイト数を照合する。
3. 疎ファイルの「論理サイズ」は、実際にダウンロード済みのプレフィックスよりはるかに大きいことがある。そのサイズで再開してはいけない。
4. ダウンロード中は進捗が見えること。完了後にサイズを検証してからサービスを起動する。

## 速度が急に落ちた

1. 現在のモデル、コンテキスト、chunk、投機、電力がベースラインと一致するか確認する。
2. テスト途中の設定で動いていないか見る。Web や API が表示する窓は一時的に変えられていることがある。
3. エキスパート / プレフィックスキャッシュのヒットが落ちていないか見る。
4. 長い prompt と短い対話は分けて報告し、一つの tok/s に混ぜない。

## 切り替え後の既定サービスが違う

一時的な切り替えと起動時の既定は別物である。切り替えスクリプトは今回の起動だけを担当する。再起動後は enable された unit が決める。既定を変えたら `is-enabled` と `is-active` を同時に確認する。

## チューニング方法

これらは方法であり、どれか一台のマシンのレシピではない。各項目は自分のハードウェア、モデル、負荷で測り直す。

## 投機デコード

適用：単流 decode が重み読み出しに制限され、使えるドラフタがあるとき。

先に計算してから調整する：

```
S ≈ A / (1/TE + d)
```

- `A`：平均受理長
- `TE`：ベースラインに対する検証効率
- `d`：通常の一回の前向きに対するドラフトコスト

`A` が十分大きくないと、ドラフトを長くすると遅くなる。受理率は内容で変わる。構造化テキストやコードは通常高く、自由文は低い。二つのエンジンを比べるときは tok/s と一歩あたりの受理数を同時に報告する。

損失あり検証は既定でオフ。オンにしたら別途品質ゲートを行う。

## 少ない VRAM とエキスパートキャッシュ

MoE や大きなモデルで VRAM が足りないときは、ホットなエキスパートやホットな重みをデバイスに残し、コールドなデータをホストメモリに置くことを優先する。

先に勘定する：常駐重み + エキスパートキャッシュ + KV + workspace + ランタイム余裕。キャッシュは大きいほどよいわけではない。KV や workspace を押し出すと遅くなり、OOM にもなる。

短い prompt、高い並行では、ホスト階層が遅くなることがある。分けて測る。

## KV 精度と長いコンテキスト

コンテキストが長くなると、KV が先に VRAM の壁に当たることが多い。KV 精度を下げるか、一部の KV をホストメモリへ置くと容量を稼げる。

代償は通常次のとおり：

- prefill が遅くなることがある
- 短い prompt は得をしないことがある
- 品質は対で確認する必要がある

「VRAM をどれだけ節約したか」をそのまま「どれだけ速くなったか」と書いてはいけない。

## Prefill

Prefill が遅いときはこの順で試す：

1. 再利用できるプレフィックスを再計算していないか確認する
2. chunk または同等のバッチサイズを調整する
3. prefill 精度や専用カーネルスイッチが本当に効いているか確認する
4. 電力の壁とクロックが制限されていないか見る
5. 最後にカーネル変更を考える

chunk を増やす前に VRAM を確認する。ある段で起動できることは、さらに大きい段でも起動できることを意味しない。

## セッションの再利用と復元

長いセッションを何度も開くときは、すでに計算したプレフィックスを再利用するか、状態全体をディスクへ書いて復元することを優先する。これはコールドスタートを短くするが、定常のトークンあたり速度は上げない。

復元前にモデル、量子化、コンテキスト、プレフィックスが一致するか検証する。一致しなければコールドスタートへ戻す。

## 測定の口径

- decode、prefill、TTFT は分けて報告する
- コールドスタートとキャッシュヒットは分けて報告する
- 思考のオン/オフは分けて報告する
- 異なるコンテキスト、異なる量子化、異なる並行の数字は直接比べない
- 他環境の数字は参考に留め、受け入れはこのマシンでの再測定を基準にする

## アンチパターン

- ベースラインなしでパラメータを変える
- 一度に複数項目を変え、帰属できない
- 日をまたいだ絶対値比較
- 設定が効いていないのに利益を宣言する
- マイクロベンチマークでエンドツーエンドを置き換える
- 他の GPU や他のエンジンのスコアを自分の受け入れ線にする
- 窓や速度のためにロールバック経路を捨てる

## エンジン内蔵ツール

これらは、このマシンにインストールされた推論エンジンが持つ測定、走査、キャリブレーションの入口である。実行前に、現在のインストール版がそのコマンドを本当に提供しているか確認する。どのインストールにも同じ入口があるとは仮定しない。数値、パス、ポート、モデル名はすべて自分のプレースホルダに置き換える。

チューニング前に、同じ GPU を使っているサービスを止めるか、そのツールが自分でモデルをアンロードすることを確認する。鍵は環境変数にだけ置き、コマンド文には書かない。

## このマシンにどの入口があるか確認する

```bash
"${ENGINE_CLI}" --help
"${ENGINE_CLI}" tune --help
"${ENGINE_CLI}" bench --help
"${ENGINE_BIN}" --help
```

`${ENGINE_CLI}` は制御側コマンド、`${ENGINE_BIN}` はエンジンのバイナリである。ヘルプにないサブコマンドは、存在すると仮定しない。

## `${ENGINE_CLI} tune auto`

用途：現在の設定で単一変数の交互測定を行い、ノイズを超える利益だけを残し、結果を preset として保存する。現在の設定がすでに最速なら何も変えない。

```bash
# 先看会试什么、大约多久，不启动测量
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --plan

# 快速模式；thorough 更久，确认轮次更多
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode quick --use chat
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode thorough --use coding

# 按并发负载评判；只测不存
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --concurrency "${N}" --no-save
```

よく使うスイッチ：

- `--goal speed|room|room:${MIB}`：速度を追う、または VRAM を空ける
- `--leave-ram ${PERCENT}`：システムメモリを空ける
- `--allow-small-differences`：答えが少し違いうる項目を許可する
- `--allow-not-repeatable`：実行ごとに完全には再現しない項目を許可する
- `--time ${MINUTES}`：時間を制限する
- `--output json`：スクリプトが読む

`${TUNE_TARGET}` は、インストール済みモデル名、保存済み profile、または実行設定 JSON でよい。

## `${ENGINE_CLI} tune report`

用途：前回の `tune auto` の台帳を読む。各項目がなぜ選ばれたか落ちたか、ノイズ閾値はいくつか。

```bash
"${ENGINE_CLI}" tune report
"${ENGINE_CLI}" tune report --output json
```

## `${ENGINE_CLI} presets`

用途：`tune auto` が保存した preset を管理する。起動時に実行設定へ重ねられる。

```bash
"${ENGINE_CLI}" presets list
"${ENGINE_CLI}" presets status "${TUNE_TARGET}"
"${ENGINE_CLI}" presets effective "${TUNE_TARGET}"
"${ENGINE_CLI}" presets apply "${PRESET_NAME}"
"${ENGINE_CLI}" presets recheck "${PRESET_NAME}" "${TUNE_TARGET}"
"${ENGINE_CLI}" presets undo "${PRESET_NAME}"
"${ENGINE_CLI}" presets off "${TUNE_TARGET}"
```

`effective` が見るのは「今回の起動で本当に走る値」であり、設定ファイルが書こうとしている値ではない。`recheck` は短い確認で、preset がまだ同じ速さかを見る。

## `${ENGINE_CLI} launch --tune`

用途：案内付き起動のついでに、速いまたは徹底したチューニングを走らせる。

```bash
"${ENGINE_CLI}" launch --model "${MODEL_NAME}" --tune quick --no-tui
"${ENGINE_CLI}" launch --preset "${PRESET_NAME}" --retune --no-tui
```

`--tune skip` は今回はチューニングしないことを意味する。

## `${ENGINE_CLI} tune plan` / `tune run`

用途：エンジン自身のスイッチで有界走査を行う。`plan` は何を探し、なぜ探さないかだけを説明する。`run` はベースラインと候補を測り、報告を書く。

```bash
"${ENGINE_CLI}" tune plan \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation

"${ENGINE_CLI}" tune run \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation --mode protocol \
  --prompt-tokens "${PROMPT_TOKENS}" --max-new "${MAX_NEW}"
```

`--objective` は `generation`、`prefill`、`latency` を選べる。`--mode api` は本物の HTTP API を通り、ユーザーが実際に待つ時間を確認する。`--mode protocol` はより安く、候補の走査に向く。`--hold` はある次元を固定して探さないようにできる。

## `${ENGINE_CLI} tune apply` / `tune rollback`

用途：走査報告を審査してから設定へ書く。`rollback` は適用前の設定へ戻す。

```bash
"${ENGINE_CLI}" tune status "${JOB_ID}"
"${ENGINE_CLI}" tune apply "${JOB_ID}" --config "${CONFIG_JSON}" --model-path "${MODEL_PATH}"
"${ENGINE_CLI}" tune rollback "${APPLICATION_ID}"
```

審査がない、身元が合わない、または走査が不完全なときは、apply は書き込みを拒否すべきである。

## `${ENGINE_CLI} engine calibrate`

用途：profile に対して読み取り専用の事前確認、decode 走査、審査、適用、ロールバックを行う。

```bash
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --plan
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --measure --out "${REPORT_JSON}" --exclusive
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --review-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --apply-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --rollback-result "${REPORT_JSON}"
```

`--exclusive` は、これらのデバイス上のモデルインスタンスがすべて止まっていることを意味する。

## インストールディレクトリの `tools/calibrate.py`

用途：モデル自体よりマシンに依存する設定を測る。例えばリンク分担、ドラフト信頼の下限、CPU エキスパートのスレッド数、エキスパートキャッシュの適応リズム。提案だけを印刷する。書くかどうかは呼び出し側が決める。

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/calibrate.py" "${CONFIG_JSON}"
```

必要なのは実行設定 JSON のパスであり、`--help` はない。

## `${ENGINE_CLI} bench run`

用途：固定プロトコルまたは serving スイートで再確認できるベンチマークを行い、JSON の証拠を残す。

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

標準スイートと serving スイートは口径が違う。数字を混ぜて比べない。結果を共有する前に一度読み、ホスト名と鍵が置き換わっていることを確認する。

## インストールディレクトリの高速ベンチマークスクリプト

用途：速い速度確認。本物の HTTP API を通り、短い対話、中長の prompt、複数ターンのセッションをカバーする。並行とより長い prompt は任意。標準プロトコルのベンチマークではない。スクリプトのファイル名はこのマシンの `tools/` ディレクトリに従う。

```bash
"${PYTHON}" "${QUICK_BENCH_PY}" --url "http://${HOST}:${PORT}"
"${PYTHON}" "${QUICK_BENCH_PY}" --config "${CONFIG_JSON}" --clients "${N}" --long
"${PYTHON}" "${QUICK_BENCH_PY}" --compare "${OLDER_RESULT_DIR}"
```

鍵は環境変数を使い、共有しうるコマンド記録に本物の鍵を書かない。

## インストールディレクトリの `tools/ab_engine.py`

用途：同じ設定で複数のパラメータアームを交互に比較する。

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/ab_engine.py" "${CONFIG_JSON}" "${ARM_A}" "${ARM_B}" --rounds "${ROUNDS}"
```

## インストールディレクトリの `tools/serve_load.py`

用途：すでに動いているサービスへ並行バーストを打ち、総スループットと遅延を見る。

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/serve_load.py" "http://${HOST}:${PORT}" --clients "${N}" --rounds "${ROUNDS}"
```

サーバ側でバッチスロットを開いていないと、これらのリクエストは本当には一緒に decode しない。

## エンジン `--gpu-only-full` / `--gpu-stages` / `--stats`

用途：単一トークンの GPU 下限と段階ごとの時間を見る。`--stage-timing` はカーネル回数の割合だけを報告し、時間プロファイルではない。

```bash
"${ENGINE_BIN}" --help
# 测量类开关以该引擎 --help 为准；跑完应退出，不要和在线服务抢同一张卡
```

## 別エンジンの `--profile` / `--profile-ops` / `--bench-batch`

用途：これらのスイッチを支えるエンジンバイナリで、演算子または全体のプロファイルと、バッチサイズ走査を行う。

```bash
"${ENGINE_BIN_ALT}" --help
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --profile
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --bench-batch "${N}"
```

## `${ENGINE_CLI} topo`

用途：各カードの演算、VRAM、リンク、およびカード間の帯域と遅延を測る。モデルは読み込まず、設定も変えない。

```bash
"${ENGINE_CLI}" topo
"${ENGINE_CLI}" topo --json
"${ENGINE_CLI}" topo --no-measure
```

## `${ENGINE_CLI} doctor` / `status` / `monitor`

用途：コンポーネント、現場テレメトリ、リクエスト活動の読み取り専用確認。

```bash
"${ENGINE_CLI}" doctor --live
"${ENGINE_CLI}" status --url "http://${HOST}:${PORT}" --output json
"${ENGINE_CLI}" monitor --url "http://${HOST}:${PORT}" --once
```

リモートアドレスは通常 HTTPS を要求する。資格情報は環境変数に置き、`--credential-env` でそれを指す。

## 使用の規律

1. 先に `--plan` または読み取り専用の探測を行い、それから本当に測る。
2. 測定中に他の GPU 負荷を混ぜない。
3. 自動チューニングの結果は自分の負荷で再測定する。他マシンの preset を受け入れに使ってはいけない。
4. 損失あり項目、答えが変わりうる項目は、既定では自動でオンにしない。
5. 効いたかどうかは起動ログ、プロセス引数、`presets effective` だけを認める。
6. 失敗したら、起動できた直前の設定へ戻すか、`presets undo` を使う。

## エンジン機能パラメータ

以下は用途ごとに調整可能なパラメータをまとめたものである。エンジンバイナリごとにスイッチ名は完全には同じではない。変える前にそのエンジンの `--help` を見、変えた後は起動ログを見る。どれか一台のマシンの具体的な数字をコピーして目標にしてはいけない。

一度に動かすのは一類だけ。コンテキスト、chunk、並行、キャッシュを増やす前に、VRAM とメモリの残りを見る。

## コンテキストと KV

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--max-context` / `--ctx` / `--capacity` | 一度に覚えられるトークン上限 | 窓が大きくなると KV と一部の workspace が一緒に増える |
| `--kv` | KV の格納形式。例えばより高い精度、8-bit、4-bit、または混合形式 | VRAM を節約する。速度と品質が変わりうるので別に測る |
| `--kv-swa` | スライディング窓注意の経路の KV 形式 | 対応する層だけに効く。主 KV と混同しない |
| `--kv-resident` | 層ごとに VRAM に残す KV 単位数。残りはホストメモリへ置ける | 現在のコンテキストより低いと、decode が明らかに遅くなることがある |
| `--kv-grow` | 実際に使った長さだけ KV が VRAM を占める | 節約した VRAM は通常エキスパートキャッシュへ戻る |
| `--kv-spill-dir` | KV をディスクへ落とすディレクトリ | 先にディスク空きと復元パスを確認する |
| `--rope-scaling` および関連する yarn スイッチ | コンテキストを学習長の外へ広げる | 品質と速度の両方を測り直す |

長いコンテキストでは先に KV の勘定をし、それから精度、常駐、または窓の短縮を決める。

## Prefill とバッチサイズ

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--prefill` / `--prefill-chunk` | 一度に読む prompt トークン数 | 大きいほど長い prompt は速くなりやすいが、VRAM をより使う。ある段で起動できることは、さらに大きい段でも起動できることを意味しない |
| `--prefill auto` | いま貸し出せるバッファから chunk を自動選択する | なお VRAM とエキスパートキャッシュに制約される |
| `--prefill-pipe` | 複数カードの層分割で、各段階が同時に prompt を読む | 比率を誤ると遅くなる。このマシンで測る |
| `--prefill-yield-tokens` | バッチ時に prompt 読みと decode を交互にする粒度 | 並行サービスでのみ意味がある |
| `--prefill-fp8` | prompt 経路がより低い精度を使うか | 数値が変わりうる。品質ゲートを行う |
| `--short-read` | ごく短い新しいテキストを decode 窓へ回す | 短いリクエストと長い prompt は分けて見る |

Prefill が遅いときは、まず再利用できるプレフィックスを再計算していないか確認し、それから chunk と精度を動かす。

## 並行、バッチ、スケジューリング

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--batch` / `--slots` / `--parallel` | 同時に decode するリクエスト路数 | 一路増えるごとに追加の KV と workspace が要る。一部のドラフタは並行を制限する |
| `--batch-mtp` | 各バッチスロットでもドラフト検証を行う | ドラフト層が必要で、追加の VRAM を使う |
| `--batch-groups` | 複数カードの層分割でスロットを複数のパイプライン群に分ける | 層分割配備でのみ考える |
| `--pipeline-windows` | 複数カードで検証窓を重ねる | 既定方針はバックエンドで違う。ログに従う |
| サーバ側 `--max-queue` / `--queue-timeout` | 待ち行列の長さと待ち上限 | 過負荷ではまず待ち行列を見、モデル自体を責めない |
| `--prefill-yield-tokens` | 長い prompt が入るとき、decode 中のスロットに道を譲る | 並行場面で TTFT と decode の揺れに影響する |

並行の利益は集約スループットと尾遅延で見る。単流 tok/s だけを見ない。

## エキスパートキャッシュとホスト階層

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--expert-cache` | VRAM に常駐させるエキスパート数、または `auto` | 小さすぎると遅くなる。大きすぎると KV を押し出すことがある |
| `--expert-cache-per-layer` | 先着順ではなく、層ごとのキャッシュスロット | 同じスロット数ならヒット分布は通常より妥当 |
| `--expert-profile` | 事前に集計したホットエキスパート表でキャッシュを埋める | 表は現在のモデルと量子化に一致しなければならない |
| `--adapt-every` / `--adapt-swaps` / `--adapt-decay` | キャッシュをどれだけ頻繁に調整するか、一度に何回入れ替えるか、古い熱がどれだけ速く減衰するか | 適応を切ると明らかに遅くなることがある。入れ替えすぎても必ずしも良くない |
| `--adapt-async` | 適応入れ替えを検証窓の間に行う | 実行ごとに再現しなくなることがある |
| `--pcie-frac` | ミスしたエキスパートのうち、バス経由で GPU 上で計算する割合 | リンクが遅い、または CPU が速いとき、割合が高すぎると遅くなる |
| `--resident-experts` / `--mmap-experts` | 低メモリマシンでのエキスパート常駐またはマップ方針 | 冷熱の経路が違う。分けて測る |
| `--ram-keep-gib` | システムに残すメモリ | 残しすぎないとマシンをスワップへ押し出す |
| `--cpu-ffn` / `--host-selector` | 一部の計算を CPU へ置く | より大きい chunk を得られることがあるが、decode や prefill が遅くなることがある |

先に勘定する：常駐重み + エキスパートキャッシュ + KV + workspace + 余裕。

## 投機デコードとドラフト

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--draft` / `--drafting` | ドラフト源：内蔵の多層予測、外部ドラフトモデル、またはオフ | オフにすると VRAM を節約できる。decode は通常遅くなる |
| `--spec` / `--draft-k` | 各検証窓で何トークン推測するか | 窓は大きいほどよいわけではない。受理長が足りないと遅くなる |
| `--spec-min-p` / `--draft-conf` | 窓を伸ばす前にドラフトがどれだけ確信している必要があるか | このマシンでキャリブレーションする。他マシンからコピーしない |
| `--mtp` | 多層予測ドラフトを読み込むか | VRAM やメモリが厳しいときはオフにできる |
| `--suffix-draft` / `--suffix` | すでに出たテキストから再利用できる接尾辞を探す | 繰り返し編集の負荷ほど得をしやすい |
| `--lookup-chain` | ドラフトの後に検索ドラフトを一段つなぐ | 既定はオフ。オンにしたら別に測る |
| `--spec-long-ctx` | prompt がとても長いとき、より短いドラフト窓を使う | 長いコンテキストと短い対話は分けて報告する |

受理率は内容で変わる。比較するときは tok/s と一歩あたりの受理数を同時に報告する。

## CPU プールとスレッド配置

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--pool-workers` | CPU エキスパートのスレッド数 | エンジン自身が選んだ数を超えると、しばしば遅くなる |
| `--pool-affinity` | スレッドを全コア、性能コア、または自動へ束縛する | 大小コアのマシンで束縛を誤ると窓全体が遅くなる |
| `--pool-cores` | ワーカーを指定の論理プロセッサへ固定する | 実験項目。既定はオフ |
| `--host-core` | 制御スレッドを最初または最後の物理コアへ置く | スレッド位置だけを動かし、割り込みの偏りを避ける |
| `--aux-cpus` | 補助スレッドが使うコア | ワーカーと同じ物理コアを奪い合わない |

この種のパラメータは通常答えを変えないが、速度は変える。混成 CPU では特にこのマシンで測る。

## VRAM 予約と弾力性

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--vram-reserve-mib` | 他のプログラム、グラフ、出力ヘッドのために残す VRAM | 残しすぎないと、起動後にデスクトップや他プロセスに押し潰されやすい |
| `--vram-elastic` | リクエストの間に一部の VRAM を返す | サーバ側の協力が必要 |
| `--gpu` / `--gpus` / `--gpu-roles` | どのカードを使うか、主カード / 補助カードはどれか | 複数カードでは先にトポロジを見、層分割かエキスパート分流かを決める |
| `--split-engine` | カード横断の分割エンジンを有効にするか | 非対応なら起動ログが理由を説明する |

## セッション再利用と prompt キャッシュ

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--prompt-cache` | リクエスト間に残すセッションチェックポイント数 | 最適化するのは再オープンであり、定常のトークンあたり速度ではない |
| `--prompt-cache-every` | 長い prompt で何トークンごとにチェックポイントを追加するか | 密すぎるとメモリを使い、疎すぎると巻き戻し時の再計算が増える |
| `--prompt-cache-spread` | チェックポイントをセッション末尾寄りに密にする | クライアントが最近の履歴をよく書き換える場合に向く |
| `--conversation-cache-mib` / `--conversation-cache-slots` | 退避セッションのメモリ予算と個数 | 短いリクエストが長いセッションのスロットを押し出すことがある |
| `--conversation-cache-min-tokens` | どれだけ長いセッションを退避するか | 短いリクエストがスロットを占めるのを避ける |

復元前にモデル、量子化、コンテキストが一致するか照合する。

## 視覚とマルチモーダル

| パラメータ | 役割 | 調整時の注意 |
|---|---|---|
| `--vision` / `--vision-mode` | 画像を読むか、エンコーダを CPU と GPU のどちらに置くか | 視覚モジュールは VRAM を使い、chunk やコンテキストを小さくせざるを得ないことがある |
| `--mmproj` / `--mmproj-ram` | 投影重みのパス、およびメモリに置くか | 配置を変えたら起動 VRAM を測り直す |

## 損失あり、または答えを変えるスイッチ

これらは既定でオフのままにし、オンにしたら別途品質ゲートを行う：

- ほとんど使われないエキスパートやルーティングの尾を飛ばす
- ビット単位の一致を保証しない、より速い長い prompt の近似
- 配置を変え、近い候補トークンをひっくり返しうるキャッシュ方針
- 速度のために用意した高速カーネル集合

自動チューニングは、明示的に許可されたときだけ、その一部を試す。

## どう変え、どう確認するか

```bash
# 看该引擎实际接受哪些开关
"${ENGINE_BIN}" --help

# 看启动后真正生效的参数
# 以进程命令行、启动日志和 /metrics 为准
```

サービスが実行設定 JSON から起動されるなら、JSON の対応フィールドを変えて再起動し、ログを照合する。制御側の `launch --set KEY=VALUE` は高度な表の環境スイッチを変えられる。具体的なキー名はその版のヘルプに従う。

パラメータが効いたかどうかは、「変えようとした値」では見ない。

## 注意事項

- 一度に一つの変数だけを変え、元の設定のバックアップを残す。
- 大きなファイルのダウンロードは進捗を表示し、再開可能な方法を使う。疎な一時ファイルを完了したプレフィックスとみなしてはいけない。
- ダウンロードやテストのプロセスを止めるときは PID で操作し、広い一致で現在のセッションを誤って殺さない。
- 設定が効いたかどうかは起動ログ、プロセス引数、`/metrics` だけを認め、「変えようとした値」は認めない。
- ノイズ範囲内の差は「未証明」と書き、向上や同等とは書かない。
- 損失ありの最適化は既定でオフにし、別途品質ゲートを行う。

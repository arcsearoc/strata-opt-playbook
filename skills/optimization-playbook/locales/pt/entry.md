---
name: optimization-playbook
description: Manual geral de ajuste de serviços de inferência. Cobre congelar a linha de base, classificar gargalos, experimentos de uma única variável, troca de serviço, diagnóstico de download e inicialização, além do ajuste, benchmarks, varreduras de parâmetros e parâmetros de recursos ajustáveis que o motor já traz. Use quando o usuário quiser implantar ou otimizar um serviço de inferência local, melhorar decode/prefill, diagnosticar problemas de API/VRAM/contexto, ou começar um ajuste sistemático.
---

# Manual de otimização

Qualquer pessoa pode começar a ajustar na própria máquina com esta skill. Primeiro confira o estado real; depois altere um único item. Os números precisam ser medidos de novo nesta máquina.

Consulte nesta ordem:

1. Fluxo de ajuste
2. Conferir primeiro o estado real
3. Modelos de comandos
4. Princípios de troca de serviço
5. Diagnóstico
6. Métodos de ajuste
7. Ferramentas incluídas no motor
8. Parâmetros de recursos do motor
9. Notas

## Quando usar / quando não usar

- **Usar**: implantar, reiniciar ou trocar o modelo de um serviço de inferência local ou de LAN; otimizar decode / prefill / TTFT / VRAM; diagnosticar falhas de API, estouro de contexto, downloads interrompidos e problemas semelhantes; chamar as ferramentas de ajuste, benchmark e varredura que o motor já traz.
- **Não usar**: treinamento ou fine-tuning; tratar pontuações de outro ambiente como meta da sua própria máquina; alterar vários parâmetros em sequência antes de registrar uma linha de base.

## Instruções de uso

1. Coloque este arquivo onde o Agent possa lê-lo, ou descompacte o zip / `.skill` e leia o `SKILL.md` que ele contém.
2. Consulte neste arquivo o tópico correspondente: fluxo de ajuste, modelos de comandos, diagnóstico, métodos de ajuste, ferramentas incluídas no motor, parâmetros de recursos do motor.
3. Hosts, caminhos, portas, nomes de modelo e chaves de todos os comandos são marcadores; substitua-os pelos seus próprios valores antes de executar.
4. Coloque chaves, senhas e tokens apenas em variáveis de ambiente ou em um arquivo local de segredos. Não os escreva na skill, em trechos de log nem em respostas do chat.

## Fluxo de ajuste

Copie e acompanhe:

```
- [ ] 1. 记录现场：引擎版本、模型与量化、上下文、KV、投机、功耗、驱动、并发、冷/暖
- [ ] 2. 冻结基线：同一负载至少重复测量，得到噪声范围
- [ ] 3. 分类瓶颈：单流 decode、并发、prefill/TTFT、显存墙、启动恢复
- [ ] 4. 选杠杆：配置 → 调度 → 内存/量化 → 内核
- [ ] 5. 单变量 A/B：同会话交错，保留回滚路径
- [ ] 6. 过门：正确性/质量不掉，收益超出噪声
- [ ] 7. 写回：生效参数以启动日志和实际产物为准
```

## 1. Congelar a linha de base

Registre estes campos. Se faltar algum, complete-o antes de alterar qualquer coisa:

- Versões do motor e dos componentes
- Modelo, quantização e se o caminho dos pesos está completo
- Limite de contexto, precisão de KV e política de residência
- Configuração de especulação / rascunho
- Chunk de prefill ou tamanho de lote equivalente
- Classe do modelo de GPU, driver, limite de potência, e se a área de trabalho ou outros processos ocupam VRAM
- Memória do sistema, e se o disco é o que guarda o modelo e o spill
- Carga: comprimento do prompt, comprimento da saída, frio/quente, concorrência, pensamento ligado/desligado, tipo de corpus

A linha de base deve incluir pelo menos:

| Métrica | Como medir |
|---|---|
| decode tok/s | Comprimento de saída fixo; descartar a primeira inicialização a frio |
| prefill tok/s / TTFT | Prompt a frio com `reused=0` |
| VRAM de pico | Indicar se é da GPU inteira ou do processo |
| Qualidade | Comparação pareada em um conjunto de tarefas ou prompts fixos |

Repita a mesma configuração para obter a faixa de ruído. Qualquer “melhoria” posterior precisa superar essa faixa.

## 2. Classificar o gargalo

| Carga | O que olhar primeiro |
|---|---|
| decode de um único fluxo | Largura de banda dos pesos, acertos de especialistas, comprimento de aceitação do rascunho, sobrecusto de lançamento por token |
| Concorrência | Se a vazão agregada sobe com o número de fluxos; se o agendamento e a reexecução do grafo ficam ociosos |
| prefill / TTFT | Chunk, custo de atenção e desquantização, se um prefixo já existente está sendo recalculado |
| Muro de VRAM | Se pesos + KV + workspace + cache estão cheios |
| Inicialização / restauração | Tempo de prefill a frio versus tempo de carga do cache |

Trate primeiro os itens de grande participação e baixo risco.

## 3. Ordem das alavancas

1. **Configuração**: contexto, chunk, janela especulativa, capacidade de cache, interruptor de pensamento, limite de potência
2. **Agendamento e runtime**: lotes, captura de grafo, ocultar esperas
3. **Dados e memória**: quantização, estratificação de KV, cache de especialistas, spill de sessão
4. **Kernels**: somente depois que as camadas acima estiverem esgotadas e houver um critério bit a bit ou de qualidade

Se o motor desta máquina oferecer ajuste automático ou calibração, use primeiro `--plan` para ver candidatos e depois meça; o resultado ainda precisa ser reavaliado com este fluxo. Os programas estão em «Ferramentas incluídas no motor»; os parâmetros, em «Parâmetros de recursos do motor».

Se o ganho esperado for menor que o ruído, não abra o item.

## 4. Disciplina experimental

- Mesma sessão, comparação intercalada
- Reinicie o estado em cada braço; não misture outra carga durante a medição
- Repita de ponta a ponta pelo menos várias vezes; informe a mediana e a dispersão
- Depois de uma alteração, use o log de inicialização para confirmar que o parâmetro realmente entrou em vigor
- Em caso de falha, volte imediatamente à configuração da linha de base

## 5. Aceitação

- O ganho de desempenho supera o ruído
- Itens sem perda produzem a mesma saída; itens com perda não mostram regressão clara de qualidade
- O serviço ainda consegue iniciar e a API retorna sucesso
- A documentação indica as condições aplicáveis e o método de reversão

Se duas rodadas seguidas não mostrarem ganho significativo, pare essa direção e passe ao próximo gargalo de maior participação.

## Conferir primeiro o estado real

```bash
# 服务与 GPU
systemctl is-active <service-a> <service-b>
nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader

# OpenAI 兼容接口
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"
```

Confirme: qual serviço está em execução, o `id` do modelo, `context_length`, a VRAM restante e o limite de potência. O nome de modelo que o cliente preenche deve ser igual ao `id` do servidor; não preencha o nome do arquivo de pesos.

## Modelos de comandos

Substitua `${...}` pelos seus próprios valores. Não escreva senhas em texto de histórico de comandos que possa ser compartilhado; prefira login com chave ou variáveis de ambiente.

## Conectar e inspecionar o estado real

```bash
ssh "${SSH_USER}@${HOST}" 'hostname; nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader; free -h'
ssh "${SSH_USER}@${HOST}" 'systemctl is-active <service>; systemctl is-enabled <service>; ss -lntp | grep "${PORT}"'
```

## Ler configuração e logs

```bash
ssh "${SSH_USER}@${HOST}" 'systemctl cat <service>'
ssh "${SSH_USER}@${HOST}" 'python3 -m json.tool "${CONFIG_JSON}"'
ssh "${SSH_USER}@${HOST}" 'tail -n 80 "${LOG_FILE}"'
```

Ao ler JSON, remova primeiro os campos secretos antes de exibi-lo.

## Iniciar, parar e trocar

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

Padrão na inicialização:

```bash
sudo systemctl enable <default-service>
sudo systemctl disable <standby-service>
```

## Aceitação da API

```bash
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"

curl -sS "http://${HOST}:${PORT}/v1/chat/completions" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"model":"'"${MODEL_ID}"'","messages":[{"role":"user","content":"ping"}],"max_tokens":32}'
```

Uma chave incorreta deve falhar; a chave correta deve retornar 200, e `model` deve ser igual ao id do servidor.

## Baixar pesos

```bash
# 进度可见、可续传
curl -C - -L --fail --retry 8 --retry-all-errors \
  -o "${MODEL_DIR}/${WEIGHT_FILE}" \
  "${DOWNLOAD_URL}"

# 完成后核对大小
stat -c%s "${MODEL_DIR}/${WEIGHT_FILE}"
```

Se o baixador criar um arquivo temporário esparso, confirme primeiro que o que foi baixado é um prefixo contínuo e depois decida se a retomada é segura.

## Alteração de uma única variável

```bash
cp "${CONFIG_JSON}" "${CONFIG_JSON}.bak"
# 只改一个字段，例如上下文、chunk 或某个环境开关
sudo systemctl restart <service>
# 用日志和 /metrics 确认新值已生效，再测基线同一负载
```

## Potência e estado do host

```bash
nvidia-smi --query-gpu=power.limit,power.draw,clocks.sm --format=csv
# 仅在用户明确要求时调整
sudo nvidia-smi -pl "${POWER_LIMIT_W}"
```

Depois do ajuste, meça de novo a mesma carga da linha de base e confirme que o serviço ainda retorna sucesso.

## Pontos de entrada de ajuste incluídos no motor

Substitua `${ENGINE_CLI}`, `${ENGINE_BIN}` e `${CONTROL_DIR}` pelos caminhos reais desta máquina. Execute `--help` primeiro; não chame um subcomando que não esteja listado.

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

Os detalhes completos estão em «Ferramentas incluídas no motor». O significado dos parâmetros está em «Parâmetros de recursos do motor».

## Princípios de troca de serviço

Na mesma GPU e na mesma porta, normalmente só um serviço de inferência pode ser executado.

1. Pare o serviço atual.
2. Espere a VRAM cair até o limiar de ociosidade.
3. Inicie o serviço de destino.
4. Consulte `/v1/models` até obter sucesso.
5. Se precisar alterar o padrão na inicialização, altere então enable/disable; uma troca temporária não deve alterar o autoinício, a menos que o usuário peça isso de forma explícita.

Os comandos estão em «Modelos de comandos» acima.

## Diagnóstico

1. Se o processo está ativo, se a porta está escutando e se está vinculada apenas ao loopback.
2. Se a chave de API coincide com o servidor; uma chave incorreta deve retornar 401.
3. Se o id do modelo coincide.
4. Se a requisição ultrapassa o contexto; a maioria dos motores não trunca automaticamente.
5. Se os logs mostram OOM, um download interrompido, ou um problema de proxy ou DNS.
6. Se o Host do proxy reverso ou do túnel está na lista de permissão.

Procure pelo sintoma; não altere parâmetros primeiro.

## O serviço não responde

1. Se o processo existe e a porta está escutando.
2. Se o endereço de escuta é `0.0.0.0` ou apenas `127.0.0.1`. Quando o acesso pela LAN falhar, verifique isto primeiro.
3. Se o firewall local, o proxy reverso ou o túnel encaminham para a porta correta.
4. Se o Host da requisição está na lista de permissão do serviço; um domínio de túnel ausente da lista costuma retornar 403.

## 401 / a chave não entra em vigor

1. Se a chave do cliente coincide com a configuração do servidor.
2. Se, após um reinício, ainda se lê a configuração antiga ou as variáveis de ambiente antigas.
3. Se uma chave nova gerada automaticamente sobrescreveu a chave antiga que o cliente ainda usa.
4. Teste uma vez com a chave correta e outra com uma chave incorreta antes de alterar a configuração.

## 404 / modelo não encontrado

O nome de modelo do cliente deve ser igual ao `id` retornado por `/v1/models`. O nome do arquivo de pesos, o nome de exibição e o sufixo de quantização podem diferir do id do servidor. O serviço em si pode estar saudável.

## 400 / estouro de contexto

Quando o número de tokens da requisição mais o comprimento de geração reservado ultrapassa a janela, o motor pode rejeitar a requisição em vez de truncá-la. Trate isso encurtando a sessão, abrindo uma conversa nova ou, se a VRAM permitir, aumentando o limite de contexto e medindo de novo velocidade e VRAM.

## Falha de inicialização ou OOM

1. Primeiro pare outros serviços que ocupem a mesma GPU e confirme que a VRAM foi liberada.
2. Reduza o contexto, o chunk, a concorrência ou o uso do módulo de visão, e inicie de novo.
3. Antes de aumentar o chunk ou o contexto, olhe a VRAM livre; conseguir iniciar não significa que uma requisição em regime permanente não vá causar OOM.
4. Depois de uma falha, volte à configuração anterior que conseguia iniciar.

## Download lento, interrupção ou conclusão falsa

1. Verifique se o proxy, o DNS e o espelho estão acessíveis.
2. Retome com um método que suporte Range e verifique a contagem de bytes de destino.
3. O “tamanho lógico” de um arquivo esparso pode ser bem maior que o prefixo realmente baixado; não retome a partir desse tamanho.
4. O download precisa mostrar progresso; ao terminar, verifique o tamanho e depois inicie o serviço.

## A velocidade cai de repente

1. Confirme que o modelo, o contexto, o chunk, a especulação e a potência atuais coincidem com a linha de base.
2. Verifique se está em execução uma configuração de meio de teste; a janela mostrada pela interface web ou pela API pode ter sido alterada temporariamente.
3. Verifique se a taxa de acerto do cache de especialistas/prefixos caiu.
4. Informe prompts longos e conversas curtas em separado; não os misture em um único tok/s.

## O serviço padrão está errado depois de uma troca

Uma troca temporária e o padrão na inicialização são duas coisas distintas. O script de troca é responsável apenas por esta inicialização; após reiniciar, a unit habilitada continua decidindo. Depois de alterar o padrão, verifique ao mesmo tempo `is-enabled` e `is-active`.

## Métodos de ajuste

Estes são métodos, não uma receita de nenhuma máquina específica. Meça de novo cada item no seu próprio hardware, modelo e carga.

## Decodificação especulativa

Aplica-se quando: o decode de um único fluxo está limitado pela leitura de pesos e há um redator de rascunhos utilizável.

Calcule primeiro e depois ajuste:

```
S ≈ A / (1/TE + d)
```

- `A`: comprimento médio de aceitação
- `TE`: eficiência de verificação em relação à linha de base
- `d`: custo do rascunho em relação a um passo para a frente comum

Se `A` não for grande o bastante, um rascunho mais longo será mais lento. A taxa de aceitação varia com o conteúdo: texto estruturado ou código costuma ser mais alto; texto livre, mais baixo. Ao comparar dois motores, informe tanto tok/s quanto aceitações por passo.

A verificação com perda fica desligada por padrão; depois de ligá-la, execute um portão de qualidade à parte.

## Pouca VRAM e cache de especialistas

Quando um MoE ou um modelo grande não tem VRAM suficiente, prefira deixar no dispositivo os especialistas ou pesos quentes e colocar os dados frios na memória do host.

Liste primeiro a conta: pesos residentes + cache de especialistas + KV + workspace + folga de runtime. Um cache maior nem sempre é melhor; expulsar KV ou workspace deixa as coisas mais lentas ou causa OOM.

Com prompts curtos e alta concorrência, a estratificação no host pode ficar mais lenta; meça esses casos em separado.

## Precisão de KV e contexto longo

Quando o contexto cresce, o KV costuma bater primeiro no muro de VRAM. Reduzir a precisão de KV ou colocar parte do KV na memória do host pode ganhar capacidade.

Os custos habituais são:

- O prefill pode ficar mais lento
- Prompts curtos podem não se beneficiar
- A qualidade precisa de uma verificação pareada

Não escreva “quanta VRAM foi economizada” diretamente como “quanto mais rápido ficou”.

## Prefill

Quando o prefill estiver lento, tente nesta ordem:

1. Confirme que um prefixo reutilizável não está sendo recalculado
2. Ajuste o chunk ou o tamanho de lote equivalente
3. Verifique se a precisão de prefill ou o interruptor de kernel dedicado realmente entrou em vigor
4. Verifique se o muro de potência e os clocks estão limitados
5. Só então considere alterar kernels

Confirme a VRAM antes de aumentar o chunk. Conseguir iniciar em um degrau não significa que o próximo degrau maior também consiga iniciar.

## Reutilização e restauração de sessão

Quando uma sessão longa é aberta repetidamente, prefira reutilizar um prefixo já calculado, ou gravar todo o estado em disco e restaurá-lo. Isso encurta a inicialização a frio; não aumenta a velocidade por token em regime permanente.

Antes de restaurar, verifique se coincidem o modelo, a quantização, o contexto e o prefixo; se não coincidirem, volte a uma inicialização a frio.

## Convenções de medição

- Informe decode, prefill e TTFT em separado
- Informe em separado a inicialização a frio e os acertos de cache
- Informe em separado o pensamento ligado e desligado
- Não compare diretamente números de contextos, quantizações ou níveis de concorrência diferentes
- Números de outros ambientes são só referência; a aceitação se baseia em medir de novo nesta máquina

## Antipadrões

- Alterar parâmetros sem linha de base
- Alterar vários itens de uma vez, de modo que o resultado não possa ser atribuído
- Comparar valores absolutos entre dias
- Declarar um ganho quando a configuração não entrou em vigor
- Usar um microbenchmark no lugar de uma medição de ponta a ponta
- Tratar pontuações de outra GPU ou de outro motor como a sua própria linha de aceitação
- Abrir mão do caminho de reversão em troca de uma janela maior ou mais velocidade

## Ferramentas incluídas no motor

Estes são os pontos de entrada de medição, varredura e calibração que acompanham o motor de inferência instalado nesta máquina. Confirme que a versão instalada realmente oferece o comando antes de executá-lo. Não assuma que cada instalação tem o mesmo conjunto de pontos de entrada. Substitua números, caminhos, portas e nomes de modelo pelos seus próprios marcadores.

Antes de ajustar, pare o serviço que ocupa a mesma GPU, ou confirme que a ferramenta descarrega o modelo por conta própria. Coloque as chaves apenas em variáveis de ambiente; não as escreva no texto do comando.

## Como confirmar quais pontos de entrada esta máquina tem

```bash
"${ENGINE_CLI}" --help
"${ENGINE_CLI}" tune --help
"${ENGINE_CLI}" bench --help
"${ENGINE_BIN}" --help
```

`${ENGINE_CLI}` é o comando do plano de controle; `${ENGINE_BIN}` é o binário do motor. Se um subcomando não estiver na ajuda, não assuma que ele existe.

## `${ENGINE_CLI} tune auto`

Finalidade: executar medições intercaladas de uma única variável na configuração atual, manter apenas ganhos que superem o ruído e salvar o resultado como um preset. Se as configurações atuais já forem as mais rápidas, não altera nada.

```bash
# 先看会试什么、大约多久，不启动测量
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --plan

# 快速模式；thorough 更久，确认轮次更多
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode quick --use chat
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode thorough --use coding

# 按并发负载评判；只测不存
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --concurrency "${N}" --no-save
```

Interruptores comuns:

- `--goal speed|room|room:${MIB}`: buscar velocidade, ou deixar VRAM livre
- `--leave-ram ${PERCENT}`: deixar memória do sistema livre
- `--allow-small-differences`: permitir itens cujas respostas possam diferir um pouco
- `--allow-not-repeatable`: permitir itens que não são totalmente repetíveis de uma execução para outra
- `--time ${MINUTES}`: limitar a duração
- `--output json`: para scripts lerem

`${TUNE_TARGET}` pode ser um nome de modelo instalado, um profile salvo ou um JSON de configuração de execução.

## `${ENGINE_CLI} tune report`

Finalidade: ler o livro-razão do último `tune auto`: por que cada item foi selecionado ou rejeitado e qual era o limiar de ruído.

```bash
"${ENGINE_CLI}" tune report
"${ENGINE_CLI}" tune report --output json
```

## `${ENGINE_CLI} presets`

Finalidade: gerenciar presets salvos por `tune auto`. Na inicialização eles são sobrepostos à configuração de execução.

```bash
"${ENGINE_CLI}" presets list
"${ENGINE_CLI}" presets status "${TUNE_TARGET}"
"${ENGINE_CLI}" presets effective "${TUNE_TARGET}"
"${ENGINE_CLI}" presets apply "${PRESET_NAME}"
"${ENGINE_CLI}" presets recheck "${PRESET_NAME}" "${TUNE_TARGET}"
"${ENGINE_CLI}" presets undo "${PRESET_NAME}"
"${ENGINE_CLI}" presets off "${TUNE_TARGET}"
```

`effective` mostra “os valores que esta inicialização realmente vai executar”, não os valores que o arquivo de configuração pretende gravar. `recheck` é uma verificação curta para confirmar se o preset ainda está igualmente rápido.

## `${ENGINE_CLI} launch --tune`

Finalidade: executar ajuste rápido ou completo como parte de uma inicialização guiada.

```bash
"${ENGINE_CLI}" launch --model "${MODEL_NAME}" --tune quick --no-tui
"${ENGINE_CLI}" launch --preset "${PRESET_NAME}" --retune --no-tui
```

`--tune skip` significa não ajustar desta vez.

## `${ENGINE_CLI} tune plan` / `tune run`

Finalidade: executar uma varredura limitada nos interruptores do próprio motor. `plan` só explica o que será buscado e por que algo não é buscado; `run` mede a linha de base e os candidatos e grava um relatório.

```bash
"${ENGINE_CLI}" tune plan \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation

"${ENGINE_CLI}" tune run \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation --mode protocol \
  --prompt-tokens "${PROMPT_TOKENS}" --max-new "${MAX_NEW}"
```

`--objective` pode ser `generation`, `prefill` ou `latency`. `--mode api` usa a API HTTP real para confirmar o que o usuário realmente espera; `--mode protocol` é mais barato e adequado para varrer candidatos. `--hold` pode fixar uma dimensão para que ela não seja buscada.

## `${ENGINE_CLI} tune apply` / `tune rollback`

Finalidade: gravar a configuração somente depois de revisar o relatório da varredura; `rollback` restaura a configuração de antes da aplicação.

```bash
"${ENGINE_CLI}" tune status "${JOB_ID}"
"${ENGINE_CLI}" tune apply "${JOB_ID}" --config "${CONFIG_JSON}" --model-path "${MODEL_PATH}"
"${ENGINE_CLI}" tune rollback "${APPLICATION_ID}"
```

Se não houve revisão, a identidade não coincide ou a varredura está incompleta, apply deve recusar a gravação.

## `${ENGINE_CLI} engine calibrate`

Finalidade: executar uma pré-checagem somente leitura, uma varredura de decode, revisão, aplicação e reversão em um profile.

```bash
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --plan
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --measure --out "${REPORT_JSON}" --exclusive
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --review-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --apply-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --rollback-result "${REPORT_JSON}"
```

`--exclusive` significa que todas as instâncias de modelo nesses dispositivos já foram paradas.

## `tools/calibrate.py` no diretório de instalação

Finalidade: medir ajustes que dependem mais da máquina do que do modelo em si, como a cota de enlace, o piso de confiança do rascunho, o número de threads de especialistas na CPU e o ritmo de adaptação do cache de especialistas. Ele só imprime sugestões; quem chama decide se as grava.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/calibrate.py" "${CONFIG_JSON}"
```

Ele quer um caminho de JSON de configuração de execução, e não tem `--help`.

## `${ENGINE_CLI} bench run`

Finalidade: executar um benchmark revisável sob um protocolo fixo ou um conjunto serving, e deixar evidência JSON.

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

O conjunto padrão e o conjunto serving usam convenções diferentes; não misture os números. Antes de compartilhar resultados, leia-os e confirme que nomes de host e chaves foram substituídos.

## Script de benchmark rápido no diretório de instalação

Finalidade: uma verificação rápida de velocidade. Usa a API HTTP real e cobre conversas curtas, prompts de comprimento médio a longo e sessões de vários turnos; concorrência e prompts mais longos são opcionais. Não é um benchmark de protocolo padrão. Use o nome de arquivo do script do diretório `tools/` desta máquina.

```bash
"${PYTHON}" "${QUICK_BENCH_PY}" --url "http://${HOST}:${PORT}"
"${PYTHON}" "${QUICK_BENCH_PY}" --config "${CONFIG_JSON}" --clients "${N}" --long
"${PYTHON}" "${QUICK_BENCH_PY}" --compare "${OLDER_RESULT_DIR}"
```

Coloque a chave em uma variável de ambiente; não escreva a chave real em um registro de comandos que possa ser compartilhado.

## `tools/ab_engine.py` no diretório de instalação

Finalidade: intercalar vários braços de parâmetros sob a mesma configuração.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/ab_engine.py" "${CONFIG_JSON}" "${ARM_A}" "${ARM_B}" --rounds "${ROUNDS}"
```

## `tools/serve_load.py` no diretório de instalação

Finalidade: enviar uma rajada concorrente a um serviço em execução e olhar a vazão total e a latência.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/serve_load.py" "http://${HOST}:${PORT}" --clients "${N}" --rounds "${ROUNDS}"
```

O servidor precisa ter os slots de lote ativados, senão essas requisições não farão decode juntas de verdade.

## Motor `--gpu-only-full` / `--gpu-stages` / `--stats`

Finalidade: ver o piso de GPU de um único token e o tempo por etapa. `--stage-timing` informa só a participação da contagem de kernels, não um perfil de tempo.

```bash
"${ENGINE_BIN}" --help
# 测量类开关以该引擎 --help 为准；跑完应退出，不要和在线服务抢同一张卡
```

## `--profile` / `--profile-ops` / `--bench-batch` de outro motor

Finalidade: executar um perfil de operador ou de passagem completa, e uma varredura de tamanho de lote, em um binário de motor que suporte esses interruptores.

```bash
"${ENGINE_BIN_ALT}" --help
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --profile
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --bench-batch "${N}"
```

## `${ENGINE_CLI} topo`

Finalidade: medir o cálculo, a VRAM e os enlaces de cada GPU, além da largura de banda e da latência entre GPUs. Não carrega um modelo e não altera configurações.

```bash
"${ENGINE_CLI}" topo
"${ENGINE_CLI}" topo --json
"${ENGINE_CLI}" topo --no-measure
```

## `${ENGINE_CLI} doctor` / `status` / `monitor`

Finalidade: verificações somente leitura de componentes, telemetria ao vivo e atividade de requisições.

```bash
"${ENGINE_CLI}" doctor --live
"${ENGINE_CLI}" status --url "http://${HOST}:${PORT}" --output json
"${ENGINE_CLI}" monitor --url "http://${HOST}:${PORT}" --once
```

Um endereço remoto normalmente exige HTTPS. Coloque as credenciais em uma variável de ambiente e aponte `--credential-env` para ela.

## Disciplina de uso

1. Execute primeiro `--plan` ou uma sonda somente leitura, e depois meça de verdade.
2. Não misture outra carga de GPU durante a medição.
3. Os resultados do ajuste automático ainda precisam ser reavaliados na sua própria carga; presets de outra máquina não podem ser usados como aceitação.
4. Não ligue automaticamente itens com perda, nem itens cujas respostas possam mudar.
5. Se um ajuste entrou em vigor é decidido só pelo log de inicialização, pelos argumentos do processo e por `presets effective`.
6. Em caso de falha, volte à configuração anterior que conseguia iniciar, ou use `presets undo`.

## Parâmetros de recursos do motor

Os parâmetros ajustáveis abaixo estão agrupados por finalidade. Os nomes de interruptor não são idênticos entre binários de motor; olhe o `--help` desse motor antes de alterar, e olhe o log de inicialização depois de alterar. Não copie números concretos de nenhuma máquina e os trate como meta.

Altere só uma classe de cada vez. Antes de aumentar contexto, chunk, concorrência ou cache, confira a VRAM e a memória restantes.

## Contexto e KV

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--max-context` / `--ctx` / `--capacity` | Limite de tokens que o modelo pode lembrar de uma vez | Uma janela maior faz crescer juntos o KV e parte do workspace |
| `--kv` | Formato de armazenamento de KV, como maior precisão, 8-bit, 4-bit ou um formato misto | Economiza VRAM; pode alterar velocidade e qualidade, então meça em separado |
| `--kv-swa` | Formato de KV da via de atenção de janela deslizante | Afeta só as camadas correspondentes; não o trate como o KV principal |
| `--kv-resident` | Unidades de KV mantidas na VRAM por camada; o restante pode ir para a memória do host | Abaixo do contexto atual, o decode pode ficar visivelmente mais lento |
| `--kv-grow` | O KV ocupa VRAM só pelo comprimento realmente usado | A VRAM economizada costuma voltar para o cache de especialistas |
| `--kv-spill-dir` | Diretório em que o KV é gravado no disco | Confirme primeiro o espaço em disco e o caminho de restauração |
| `--rope-scaling` e interruptores yarn relacionados | Estender o contexto além do comprimento de treinamento | Meça de novo qualidade e velocidade |

Para contexto longo, calcule primeiro a conta de KV e depois decida precisão, residência ou uma janela mais curta.

## Prefill e tamanho de lote

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--prefill` / `--prefill-chunk` | Tokens de prompt lidos em uma passagem | Maior costuma acelerar prompts longos, mas usa mais VRAM; conseguir iniciar em um degrau não significa que o próximo degrau maior também consiga iniciar |
| `--prefill auto` | Escolher o chunk automaticamente a partir do buffer que pode ser emprestado agora | Continua limitado pela VRAM e pelo cache de especialistas |
| `--prefill-pipe` | Na divisão de camadas multi-GPU, deixar as etapas lerem o prompt ao mesmo tempo | Uma proporção errada deixa mais lento; meça nesta máquina |
| `--prefill-yield-tokens` | Granularidade de intercalação de leituras de prompt com decode durante o lote | Só faz sentido em serviço concorrente |
| `--prefill-fp8` | Se a via do prompt usa menor precisão | Pode alterar os valores numéricos; execute um portão de qualidade |
| `--short-read` | Encaminhar texto novo muito curto pela janela de decode | Olhe em separado requisições curtas e prompts longos |

Quando o prefill estiver lento, confirme primeiro que um prefixo reutilizável não está sendo recalculado, e depois altere chunk e precisão.

## Concorrência, lotes e agendamento

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--batch` / `--slots` / `--parallel` | Número de requisições que fazem decode ao mesmo tempo | Cada fluxo extra precisa de KV e workspace extras; alguns redatores de rascunhos limitam a concorrência |
| `--batch-mtp` | Também executar verificação de rascunho em cada slot de lote | Precisa de camadas de rascunho e de VRAM extra |
| `--batch-groups` | Dividir os slots em vários grupos de pipeline na divisão de camadas multi-GPU | Considere só em implantação em camadas |
| `--pipeline-windows` | Sobrepor janelas de verificação entre GPUs | A política padrão varia conforme o backend; confie no log |
| `--max-queue` / `--queue-timeout` do servidor | Comprimento da fila e limite de espera | Em sobrecarga, olhe a fila antes de culpar o modelo |
| `--prefill-yield-tokens` | Ceder aos slots que estão fazendo decode quando um prompt longo é inserido | Afeta o TTFT e o jitter de decode sob concorrência |

Julgue os ganhos de concorrência pela vazão agregada e pela latência de cauda, não só pelo tok/s de um único fluxo.

## Cache de especialistas e estratificação no host

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--expert-cache` | Número de especialistas mantidos residentes na VRAM, ou `auto` | Pequeno demais deixa mais lento; grande demais pode expulsar o KV |
| `--expert-cache-per-layer` | Slots de cache por camada em vez de primeiro a chegar, primeiro a ser servido | A distribuição de acertos costuma ser mais razoável com o mesmo número de slots |
| `--expert-profile` | Preencher o cache a partir de uma tabela pré-calculada de especialistas quentes | A tabela precisa coincidir com o modelo e a quantização atuais |
| `--adapt-every` / `--adapt-swaps` / `--adapt-decay` | Com que frequência o cache é ajustado, quantas trocas de cada vez e quão rápido o calor antigo decai | Desligar a adaptação pode deixar visivelmente mais lento; trocar com frequência demais não é necessariamente melhor |
| `--adapt-async` | Executar trocas adaptativas entre janelas de verificação | Pode deixar de ser repetível de uma execução para outra |
| `--pcie-frac` | Que parcela dos especialistas em falta vai pelo barramento para ser calculada na GPU | Se o enlace for lento ou a CPU for rápida, uma parcela alta demais fica mais lenta |
| `--resident-experts` / `--mmap-experts` | Política de residência ou mapeamento de especialistas em máquinas com pouca memória | Os caminhos frio e quente diferem; meça-os em separado |
| `--ram-keep-gib` | Memória deixada para o sistema | Pouca demais empurra a máquina para o swap |
| `--cpu-ffn` / `--host-selector` | Mover parte do cálculo para a CPU | Pode ganhar um chunk maior, mas o decode ou o prefill podem ficar mais lentos |

Liste primeiro a conta: pesos residentes + cache de especialistas + KV + workspace + folga.

## Decodificação especulativa e rascunhos

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--draft` / `--drafting` | Origem do rascunho: predição multicamada integrada, um modelo de rascunho externo, ou desligado | Desligar economiza VRAM; o decode costuma ficar mais lento |
| `--spec` / `--draft-k` | Quantos tokens adivinhar em cada janela de verificação | Uma janela maior nem sempre é melhor; se o comprimento de aceitação não bastar, fica mais lento |
| `--spec-min-p` / `--draft-conf` | Quão confiante um rascunho precisa estar antes de alongar a janela | Deve ser calibrado nesta máquina; não copie de outra máquina |
| `--mtp` | Se carregar rascunhos de predição multicamada | Pode ser desligado quando a VRAM ou a memória estiverem apertadas |
| `--suffix-draft` / `--suffix` | Procurar sufixos reutilizáveis no texto que já apareceu | Cargas de edição repetida têm mais chance de se beneficiar |
| `--lookup-chain` | Anexar um rascunho de busca depois do rascunho | Desligado por padrão; meça em separado depois de ligar |
| `--spec-long-ctx` | Usar uma janela de rascunho mais curta quando o prompt for muito longo | Informe em separado o contexto longo e as conversas curtas |

A taxa de aceitação varia com o conteúdo. Ao comparar, informe tanto tok/s quanto aceitações por passo.

## Pool de CPU e posicionamento de threads

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--pool-workers` | Número de threads de especialistas na CPU | Ultrapassar o número que o próprio motor escolheu costuma ficar mais lento |
| `--pool-affinity` | Vincular threads a todos os núcleos, aos de desempenho ou a automático | Em máquinas big.LITTLE, uma vinculação errada deixa toda a janela mais lenta |
| `--pool-cores` | Fixar trabalhadores em processadores lógicos específicos | Experimental; desligado por padrão |
| `--host-core` | Colocar a thread de controle no primeiro ou no último núcleo físico | Só move o posicionamento de threads, para evitar agrupamento de interrupções |
| `--aux-cpus` | Quais núcleos as threads auxiliares usam | Não dispute com os trabalhadores o mesmo núcleo físico |

Esses parâmetros normalmente não alteram a resposta, mas alteram a velocidade. Em CPUs mistas, meça nesta máquina em particular.

## Reserva e elasticidade de VRAM

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--vram-reserve-mib` | VRAM deixada para outros programas, grafos e a cabeça de saída | Pouca demais facilita que a área de trabalho ou outros processos esgotem a VRAM depois da inicialização |
| `--vram-elastic` | Devolver parte da VRAM entre requisições | Precisa de suporte do lado do servidor |
| `--gpu` / `--gpus` / `--gpu-roles` | Quais GPUs usar, e quais são principais ou auxiliares | Em multi-GPU, olhe primeiro a topologia e depois decida divisão por camadas ou de especialistas |
| `--split-engine` | Se ativar o motor de divisão entre GPUs | Se não for suportado, o log de inicialização explicará o motivo |

## Reutilização de sessão e cache de prompt

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--prompt-cache` | Quantos pontos de verificação de sessão manter entre requisições | Otimiza a reabertura, não a velocidade por token em regime permanente |
| `--prompt-cache-every` | Gravar outro ponto de verificação a cada N tokens de um prompt longo | Denso demais usa memória; esparso demais recalcula mais ao retroceder |
| `--prompt-cache-spread` | Pontos de verificação mais densos perto do fim da sessão | Combina com clientes que reescrevem com frequência o histórico mais recente |
| `--conversation-cache-mib` / `--conversation-cache-slots` | Orçamento de memória e número de slots para sessões estacionadas | Requisições curtas podem expulsar slots de sessões longas |
| `--conversation-cache-min-tokens` | Quão longa uma sessão precisa ser antes de ser estacionada | Evita que requisições curtas ocupem slots |

Antes de restaurar, confira se coincidem o modelo, a quantização e o contexto.

## Visão e multimodal

| Parâmetro | Função | O que observar ao ajustar |
|---|---|---|
| `--vision` / `--vision-mode` | Se ler imagens, e se o codificador fica na CPU ou na GPU | O módulo de visão usa VRAM e pode forçar um chunk ou um contexto menores |
| `--mmproj` / `--mmproj-ram` | Caminho dos pesos de projeção, e se mantê-los na memória | Depois de alterar o posicionamento, meça de novo a VRAM de inicialização |

## Interruptores com perda ou que alteram a resposta

Estes devem permanecer desligados por padrão; depois de ligá-los, execute um portão de qualidade à parte:

- Pular especialistas pouco usados ou a cauda de roteamento
- Aproximações de prompt longo mais rápidas que não garantem identidade bit a bit
- Políticas de cache que alteram o posicionamento e, portanto, podem inverter tokens candidatos próximos
- Conjuntos de kernels rápidos preparados para velocidade

O ajuste automático tenta alguns destes só quando isso é permitido de forma explícita.

## Como alterar e como confirmar

```bash
# 看该引擎实际接受哪些开关
"${ENGINE_BIN}" --help

# 看启动后真正生效的参数
# 以进程命令行、启动日志和 /metrics 为准
```

Se o serviço for iniciado a partir de um JSON de configuração de execução, altere os campos correspondentes do JSON, reinicie e depois confira o log. O `launch --set KEY=VALUE` do plano de controle pode alterar interruptores de ambiente da tabela avançada; os nomes exatos das chaves seguem a ajuda dessa versão.

Se um parâmetro entrou em vigor não é decidido por “o valor que você pretendia definir”.

## Notas

- Altere só uma variável de cada vez e mantenha um backup da configuração original.
- Downloads de arquivos grandes precisam mostrar progresso e usar um método retomável; um arquivo temporário esparso não pode ser tratado como um prefixo concluído.
- Ao parar um processo de download ou de teste, opere pelo PID, para evitar que uma correspondência ampla mate a sessão atual.
- Se uma configuração entrou em vigor é decidido só pelo log de inicialização, pelos argumentos do processo e por `/metrics`, não por “o valor que você pretendia definir”.
- Escreva diferenças dentro da faixa de ruído como “não comprovado”; não as escreva como melhoria nem como equivalentes.
- Otimizações com perda permanecem desligadas por padrão e executam um portão de qualidade à parte.

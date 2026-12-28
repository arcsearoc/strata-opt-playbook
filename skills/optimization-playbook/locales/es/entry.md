---
name: optimization-playbook
description: Manual general de ajuste de servicios de inferencia. Cubre congelar la línea base, clasificar cuellos de botella, experimentos de una sola variable, cambio de servicio, diagnóstico de descarga y arranque, además del ajuste, los benchmarks, los barridos de parámetros y los parámetros de características ajustables que trae el motor. Úsalo cuando el usuario quiera desplegar u optimizar un servicio de inferencia local, mejorar decode/prefill, diagnosticar problemas de API/VRAM/contexto, o empezar un ajuste sistemático.
---

# Manual de optimización

Cualquiera puede empezar a ajustar en su propia máquina con esta skill. Primero comprueba el estado real; luego cambia un solo elemento. Los números deben volver a medirse en esta máquina.

Consulta en este orden:

1. Flujo de ajuste
2. Comprobar primero el estado real
3. Plantillas de comandos
4. Principios de cambio de servicio
5. Diagnóstico
6. Métodos de ajuste
7. Herramientas incluidas en el motor
8. Parámetros de características del motor
9. Notas

## Cuándo usarlo / cuándo no usarlo

- **Usar**: desplegar, reiniciar o cambiar el modelo de un servicio de inferencia local o de LAN; optimizar decode / prefill / TTFT / VRAM; diagnosticar fallos de API, desbordamiento de contexto, descargas interrumpidas y problemas similares; llamar a las herramientas de ajuste, benchmark y barrido que trae el motor.
- **No usar**: entrenamiento o fine-tuning; tomar las puntuaciones de otro entorno como objetivo de tu propia máquina; cambiar varios parámetros seguidos antes de registrar una línea base.

## Instrucciones de uso

1. Coloca este archivo donde el Agent pueda leerlo, o descomprime el zip / `.skill` y lee el `SKILL.md` que contiene.
2. Consulta en este archivo el tema que corresponda: flujo de ajuste, plantillas de comandos, diagnóstico, métodos de ajuste, herramientas incluidas en el motor, parámetros de características del motor.
3. Hosts, rutas, puertos, nombres de modelo y claves de todos los comandos son marcadores de posición; sustitúyelos por tus propios valores antes de ejecutar.
4. Pon claves, contraseñas y tokens solo en variables de entorno o en un archivo local de secretos. No los escribas en la skill, en extractos de registro ni en respuestas del chat.

## Flujo de ajuste

Copia y sigue:

```
- [ ] 1. 记录现场：引擎版本、模型与量化、上下文、KV、投机、功耗、驱动、并发、冷/暖
- [ ] 2. 冻结基线：同一负载至少重复测量，得到噪声范围
- [ ] 3. 分类瓶颈：单流 decode、并发、prefill/TTFT、显存墙、启动恢复
- [ ] 4. 选杠杆：配置 → 调度 → 内存/量化 → 内核
- [ ] 5. 单变量 A/B：同会话交错，保留回滚路径
- [ ] 6. 过门：正确性/质量不掉，收益超出噪声
- [ ] 7. 写回：生效参数以启动日志和实际产物为准
```

## 1. Congelar la línea base

Registra estos campos. Si falta alguno, complétalo antes de cambiar nada:

- Versiones del motor y de los componentes
- Modelo, cuantización y si la ruta de pesos está completa
- Límite de contexto, precisión de KV y política de residencia
- Configuración de especulación / borrador
- Chunk de prefill o tamaño de lote equivalente
- Clase de modelo de GPU, controlador, límite de potencia, y si el escritorio u otros procesos ocupan VRAM
- Memoria del sistema, y si el disco es el que guarda el modelo y el spill
- Carga: longitud del prompt, longitud de salida, frío/caliente, concurrencia, pensamiento activado/desactivado, tipo de corpus

La línea base debe incluir al menos:

| Métrica | Cómo medir |
|---|---|
| decode tok/s | Longitud de salida fija; descartar el primer arranque en frío |
| prefill tok/s / TTFT | Prompt en frío con `reused=0` |
| VRAM pico | Indicar si es de toda la GPU o del proceso |
| Calidad | Comparación emparejada sobre un conjunto de tareas o prompts fijos |

Repite la misma configuración para obtener el rango de ruido. Cualquier “mejora” posterior debe superar ese rango.

## 2. Clasificar el cuello de botella

| Carga | Qué mirar primero |
|---|---|
| decode de un solo flujo | Ancho de banda de pesos, aciertos de expertos, longitud de aceptación del borrador, sobrecoste de lanzamiento por token |
| Concurrencia | Si el rendimiento agregado sube con el número de flujos; si la planificación y la reejecución del grafo se quedan en espera |
| prefill / TTFT | Chunk, coste de atención y descuantización, si se está recalculando un prefijo ya existente |
| Muro de VRAM | Si pesos + KV + workspace + caché están llenos |
| Arranque / restauración | Tiempo de prefill en frío frente a tiempo de carga de caché |

Trata primero los elementos de gran peso y bajo riesgo.

## 3. Orden de palancas

1. **Configuración**: contexto, chunk, ventana especulativa, capacidad de caché, interruptor de pensamiento, límite de potencia
2. **Planificación y runtime**: lotes, captura de grafo, ocultar esperas
3. **Datos y memoria**: cuantización, estratificación de KV, caché de expertos, spill de sesión
4. **Kernels**: solo cuando las capas anteriores estén agotadas y exista un criterio bit a bit o de calidad

Si el motor de esta máquina ofrece ajuste automático o calibración, usa primero `--plan` para ver candidatos y luego mide; el resultado sigue debiendo reevaluarse con este flujo. Los programas están en «Herramientas incluidas en el motor»; los parámetros, en «Parámetros de características del motor».

Si la ganancia esperada es menor que el ruido, no abras el elemento.

## 4. Disciplina experimental

- Misma sesión, comparación intercalada
- Reinicia el estado en cada brazo; no mezcles otra carga durante la medición
- Repite de extremo a extremo al menos varias veces; informa la mediana y la dispersión
- Tras un cambio, usa el registro de arranque para confirmar que el parámetro realmente se aplicó
- Si falla, vuelve de inmediato a la configuración de línea base

## 5. Aceptación

- La ganancia de rendimiento supera el ruido
- Los elementos sin pérdida producen la misma salida; los elementos con pérdida no muestran una regresión clara de calidad
- El servicio sigue pudiendo arrancar y la API devuelve éxito
- La documentación indica las condiciones aplicables y el método de reversión

Si dos rondas seguidas no muestran una ganancia significativa, detén esta dirección y pasa al siguiente cuello de botella de mayor peso.

## Comprobar primero el estado real

```bash
# 服务与 GPU
systemctl is-active <service-a> <service-b>
nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader

# OpenAI 兼容接口
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"
```

Confirma: qué servicio está en marcha, el `id` del modelo, `context_length`, la VRAM restante y el límite de potencia. El nombre de modelo que rellena el cliente debe ser igual al `id` del servidor; no rellenes el nombre del archivo de pesos.

## Plantillas de comandos

Sustituye `${...}` por tus propios valores. No escribas contraseñas en texto de historial de comandos que se pueda compartir; prefiere inicio de sesión con clave o variables de entorno.

## Conectar e inspeccionar el estado real

```bash
ssh "${SSH_USER}@${HOST}" 'hostname; nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader; free -h'
ssh "${SSH_USER}@${HOST}" 'systemctl is-active <service>; systemctl is-enabled <service>; ss -lntp | grep "${PORT}"'
```

## Leer configuración y registros

```bash
ssh "${SSH_USER}@${HOST}" 'systemctl cat <service>'
ssh "${SSH_USER}@${HOST}" 'python3 -m json.tool "${CONFIG_JSON}"'
ssh "${SSH_USER}@${HOST}" 'tail -n 80 "${LOG_FILE}"'
```

Al leer JSON, quita primero los campos secretos antes de mostrarlo.

## Arrancar, detener y cambiar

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

Valor por defecto al arrancar:

```bash
sudo systemctl enable <default-service>
sudo systemctl disable <standby-service>
```

## Aceptación de la API

```bash
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"

curl -sS "http://${HOST}:${PORT}/v1/chat/completions" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"model":"'"${MODEL_ID}"'","messages":[{"role":"user","content":"ping"}],"max_tokens":32}'
```

Una clave incorrecta debe fallar; la clave correcta debe devolver 200, y `model` debe ser igual al id del servidor.

## Descargar pesos

```bash
# 进度可见、可续传
curl -C - -L --fail --retry 8 --retry-all-errors \
  -o "${MODEL_DIR}/${WEIGHT_FILE}" \
  "${DOWNLOAD_URL}"

# 完成后核对大小
stat -c%s "${MODEL_DIR}/${WEIGHT_FILE}"
```

Si el descargador crea un archivo temporal disperso, confirma primero que lo descargado es un prefijo continuo y luego decide si se puede reanudar.

## Cambio de una sola variable

```bash
cp "${CONFIG_JSON}" "${CONFIG_JSON}.bak"
# 只改一个字段，例如上下文、chunk 或某个环境开关
sudo systemctl restart <service>
# 用日志和 /metrics 确认新值已生效，再测基线同一负载
```

## Potencia y estado del host

```bash
nvidia-smi --query-gpu=power.limit,power.draw,clocks.sm --format=csv
# 仅在用户明确要求时调整
sudo nvidia-smi -pl "${POWER_LIMIT_W}"
```

Tras el ajuste, vuelve a medir la misma carga de línea base y confirma que el servicio sigue devolviendo éxito.

## Puntos de entrada de ajuste incluidos en el motor

Sustituye `${ENGINE_CLI}`, `${ENGINE_BIN}` y `${CONTROL_DIR}` por las rutas reales de esta máquina. Ejecuta primero `--help`; no llames a un subcomando que no aparezca.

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

Los detalles completos están en «Herramientas incluidas en el motor». El significado de los parámetros está en «Parámetros de características del motor».

## Principios de cambio de servicio

En la misma GPU y el mismo puerto, normalmente solo puede ejecutarse un servicio de inferencia.

1. Detén el servicio actual.
2. Espera a que la VRAM baje al umbral de inactividad.
3. Arranca el servicio de destino.
4. Consulta `/v1/models` hasta que tenga éxito.
5. Si necesitas cambiar el valor por defecto al arrancar, cambia entonces enable/disable; un cambio temporal no debe alterar el autoarranque salvo que el usuario lo pida de forma explícita.

Los comandos están en «Plantillas de comandos» más arriba.

## Diagnóstico

1. Si el proceso está activo, si el puerto está escuchando y si solo está enlazado al loopback.
2. Si la clave de API coincide con el servidor; una clave incorrecta debe devolver 401.
3. Si el id del modelo coincide.
4. Si la petición supera el contexto; la mayoría de los motores no truncan automáticamente.
5. Si los registros muestran OOM, una descarga interrumpida, o un problema de proxy o DNS.
6. Si el Host del proxy inverso o del túnel está en la lista de permitidos.

Busca por síntoma; no cambies parámetros primero.

## El servicio no responde

1. Si el proceso existe y el puerto está escuchando.
2. Si la dirección de escucha es `0.0.0.0` o solo `127.0.0.1`. Cuando falle el acceso desde la LAN, comprueba esto primero.
3. Si el cortafuegos local, el proxy inverso o el túnel reenvían al puerto correcto.
4. Si el Host de la petición está en la lista de permitidos del servicio; un dominio de túnel que no esté en la lista suele devolver 403.

## 401 / la clave no surte efecto

1. Si la clave del cliente coincide con la configuración del servidor.
2. Si tras un reinicio sigue leyendo la configuración antigua o las variables de entorno antiguas.
3. Si una clave nueva generada automáticamente sobrescribió la clave antigua que el cliente sigue usando.
4. Prueba una vez con la clave correcta y otra con una clave incorrecta antes de cambiar la configuración.

## 404 / modelo no encontrado

El nombre de modelo del cliente debe ser igual al `id` que devuelve `/v1/models`. El nombre del archivo de pesos, el nombre visible y el sufijo de cuantización pueden diferir del id del servidor. El servicio en sí puede estar sano.

## 400 / desbordamiento de contexto

Cuando el número de tokens de la petición más la longitud de generación reservada supera la ventana, el motor puede rechazar la petición en lugar de truncarla. Trátalo acortando la sesión, abriendo una conversación nueva o, si la VRAM lo permite, subiendo el límite de contexto y volviendo a medir velocidad y VRAM.

## Fallo de arranque u OOM

1. Primero detén otros servicios que ocupen la misma GPU y confirma que la VRAM se ha liberado.
2. Baja el contexto, el chunk, la concurrencia o el uso del módulo de visión, y vuelve a arrancar.
3. Antes de aumentar el chunk o el contexto, mira la VRAM libre; poder arrancar no significa que una petición en estado estable no vaya a hacer OOM.
4. Tras un fallo, vuelve a la configuración anterior que sí podía arrancar.

## Descarga lenta, interrupción o finalización falsa

1. Comprueba si el proxy, el DNS y el espejo son alcanzables.
2. Reanuda con un método que soporte Range y verifica el recuento de bytes de destino.
3. El “tamaño lógico” de un archivo disperso puede ser mucho mayor que el prefijo realmente descargado; no reanudes a partir de ese tamaño.
4. La descarga debe mostrar progreso; al terminar, verifica el tamaño y luego arranca el servicio.

## La velocidad cae de golpe

1. Confirma que el modelo, el contexto, el chunk, la especulación y la potencia actuales coinciden con la línea base.
2. Comprueba si se está ejecutando una configuración de mitad de prueba; la ventana que muestra la interfaz web o la API puede haberse cambiado de forma temporal.
3. Comprueba si ha bajado la tasa de aciertos de la caché de expertos/prefijos.
4. Informa por separado los prompts largos y las conversaciones cortas; no los mezcles en un solo tok/s.

## El servicio por defecto es incorrecto tras un cambio

Un cambio temporal y el valor por defecto al arrancar son dos cosas distintas. El script de cambio solo es responsable de este arranque; tras reiniciar, sigue decidiendo la unit habilitada. Tras cambiar el valor por defecto, comprueba a la vez `is-enabled` e `is-active`.

## Métodos de ajuste

Estos son métodos, no una receta de ninguna máquina concreta. Vuelve a medir cada punto en tu propio hardware, modelo y carga.

## Decodificación especulativa

Aplica cuando: el decode de un solo flujo está limitado por la lectura de pesos y hay un redactor de borradores utilizable.

Calcula primero y luego ajusta:

```
S ≈ A / (1/TE + d)
```

- `A`: longitud media de aceptación
- `TE`: eficiencia de verificación respecto a la línea base
- `d`: coste del borrador respecto a un paso hacia delante ordinario

Si `A` no es lo bastante grande, un borrador más largo será más lento. La tasa de aceptación varía con el contenido: el texto estructurado o el código suelen ser más altos; el texto libre, más bajos. Al comparar dos motores, informa tanto tok/s como aceptaciones por paso.

La verificación con pérdida está desactivada por defecto; tras activarla, ejecuta una puerta de calidad aparte.

## Poca VRAM y caché de expertos

Cuando un MoE o un modelo grande no tiene VRAM suficiente, prefiere dejar en el dispositivo los expertos o pesos calientes y poner los datos fríos en la memoria del host.

Lista primero la cuenta: pesos residentes + caché de expertos + KV + workspace + margen de runtime. Una caché más grande no siempre es mejor; expulsar KV o workspace ralentiza o provoca OOM.

Con prompts cortos y alta concurrencia, la estratificación en el host puede volverse más lenta; mide esos casos por separado.

## Precisión de KV y contexto largo

Cuando el contexto crece, KV suele chocar primero con el muro de VRAM. Bajar la precisión de KV o colocar parte del KV en la memoria del host puede ganar capacidad.

Los costes habituales son:

- El prefill puede volverse más lento
- Los prompts cortos pueden no beneficiarse
- La calidad necesita una comprobación emparejada

No escribas “cuánta VRAM se ahorró” directamente como “cuánto más rápido se volvió”.

## Prefill

Cuando el prefill es lento, prueba en este orden:

1. Confirma que no se está recalculando un prefijo reutilizable
2. Ajusta el chunk o el tamaño de lote equivalente
3. Comprueba si la precisión de prefill o el interruptor de kernel dedicado realmente se aplicaron
4. Comprueba si el muro de potencia y las frecuencias están limitados
5. Solo entonces considera cambiar kernels

Confirma la VRAM antes de aumentar el chunk. Poder arrancar en un escalón no significa que el siguiente escalón más grande también pueda arrancar.

## Reutilización y restauración de sesión

Cuando una sesión larga se abre repetidamente, prefiere reutilizar un prefijo ya calculado, o escribir todo el estado en disco y restaurarlo. Esto acorta el arranque en frío; no aumenta la velocidad por token en estado estable.

Antes de restaurar, verifica que coinciden el modelo, la cuantización, el contexto y el prefijo; si no coinciden, vuelve a un arranque en frío.

## Convenciones de medición

- Informa decode, prefill y TTFT por separado
- Informa por separado el arranque en frío y los aciertos de caché
- Informa por separado el pensamiento activado y desactivado
- No compares directamente números de contextos, cuantizaciones o niveles de concurrencia distintos
- Los números de otros entornos son solo referencia; la aceptación se basa en volver a medir en esta máquina

## Antipatrones

- Cambiar parámetros sin línea base
- Cambiar varios elementos a la vez, de modo que el resultado no se pueda atribuir
- Comparar valores absolutos entre días
- Declarar una ganancia cuando la configuración no se aplicó
- Usar un microbenchmark en lugar de una medición de extremo a extremo
- Tomar las puntuaciones de otra GPU u otro motor como tu propia línea de aceptación
- Renunciar a la vía de reversión a cambio de una ventana mayor o más velocidad

## Herramientas incluidas en el motor

Estos son los puntos de entrada de medición, barrido y calibración que trae el motor de inferencia instalado en esta máquina. Confirma que la versión instalada realmente ofrece el comando antes de ejecutarlo. No asumas que cada instalación tiene el mismo conjunto de puntos de entrada. Sustituye números, rutas, puertos y nombres de modelo por tus propios marcadores de posición.

Antes de ajustar, detén el servicio que ocupa la misma GPU, o confirma que la herramienta descarga el modelo por sí misma. Pon las claves solo en variables de entorno; no las escribas en el texto del comando.

## Cómo confirmar qué puntos de entrada tiene esta máquina

```bash
"${ENGINE_CLI}" --help
"${ENGINE_CLI}" tune --help
"${ENGINE_CLI}" bench --help
"${ENGINE_BIN}" --help
```

`${ENGINE_CLI}` es el comando del plano de control; `${ENGINE_BIN}` es el binario del motor. Si un subcomando no está en la ayuda, no asumas que existe.

## `${ENGINE_CLI} tune auto`

Propósito: ejecutar mediciones intercaladas de una sola variable sobre la configuración actual, conservar solo las ganancias que superen el ruido y guardar el resultado como un preset. Si la configuración actual ya es la más rápida, no cambia nada.

```bash
# 先看会试什么、大约多久，不启动测量
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --plan

# 快速模式；thorough 更久，确认轮次更多
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode quick --use chat
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode thorough --use coding

# 按并发负载评判；只测不存
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --concurrency "${N}" --no-save
```

Interruptores habituales:

- `--goal speed|room|room:${MIB}`: perseguir velocidad, o dejar VRAM libre
- `--leave-ram ${PERCENT}`: dejar memoria del sistema libre
- `--allow-small-differences`: permitir elementos cuyas respuestas puedan diferir un poco
- `--allow-not-repeatable`: permitir elementos que no son del todo repetibles de una ejecución a otra
- `--time ${MINUTES}`: limitar la duración
- `--output json`: para que lo lean los scripts

`${TUNE_TARGET}` puede ser un nombre de modelo instalado, un profile guardado o un JSON de configuración de ejecución.

## `${ENGINE_CLI} tune report`

Propósito: leer el libro de cuentas del último `tune auto`: por qué se seleccionó o rechazó cada elemento y cuál era el umbral de ruido.

```bash
"${ENGINE_CLI}" tune report
"${ENGINE_CLI}" tune report --output json
```

## `${ENGINE_CLI} presets`

Propósito: gestionar los presets guardados por `tune auto`. Al arrancar se superponen a la configuración de ejecución.

```bash
"${ENGINE_CLI}" presets list
"${ENGINE_CLI}" presets status "${TUNE_TARGET}"
"${ENGINE_CLI}" presets effective "${TUNE_TARGET}"
"${ENGINE_CLI}" presets apply "${PRESET_NAME}"
"${ENGINE_CLI}" presets recheck "${PRESET_NAME}" "${TUNE_TARGET}"
"${ENGINE_CLI}" presets undo "${PRESET_NAME}"
"${ENGINE_CLI}" presets off "${TUNE_TARGET}"
```

`effective` muestra “los valores que este arranque realmente ejecutará”, no los valores que el archivo de configuración pretende escribir. `recheck` es una comprobación corta para confirmar si el preset sigue siendo igual de rápido.

## `${ENGINE_CLI} launch --tune`

Propósito: ejecutar un ajuste rápido o exhaustivo como parte de un arranque guiado.

```bash
"${ENGINE_CLI}" launch --model "${MODEL_NAME}" --tune quick --no-tui
"${ENGINE_CLI}" launch --preset "${PRESET_NAME}" --retune --no-tui
```

`--tune skip` significa no ajustar esta vez.

## `${ENGINE_CLI} tune plan` / `tune run`

Propósito: ejecutar un barrido acotado sobre los interruptores propios del motor. `plan` solo explica qué se buscará y por qué algo no se busca; `run` mide la línea base y los candidatos y escribe un informe.

```bash
"${ENGINE_CLI}" tune plan \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation

"${ENGINE_CLI}" tune run \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation --mode protocol \
  --prompt-tokens "${PROMPT_TOKENS}" --max-new "${MAX_NEW}"
```

`--objective` puede ser `generation`, `prefill` o `latency`. `--mode api` usa la API HTTP real para confirmar lo que el usuario realmente espera; `--mode protocol` es más barato y adecuado para barrer candidatos. `--hold` puede fijar una dimensión para que no se busque.

## `${ENGINE_CLI} tune apply` / `tune rollback`

Propósito: escribir la configuración solo después de revisar el informe del barrido; `rollback` restaura la configuración anterior a la aplicación.

```bash
"${ENGINE_CLI}" tune status "${JOB_ID}"
"${ENGINE_CLI}" tune apply "${JOB_ID}" --config "${CONFIG_JSON}" --model-path "${MODEL_PATH}"
"${ENGINE_CLI}" tune rollback "${APPLICATION_ID}"
```

Si no hubo revisión, la identidad no coincide o el barrido está incompleto, apply debe negarse a escribir.

## `${ENGINE_CLI} engine calibrate`

Propósito: ejecutar una precomprobación de solo lectura, un barrido de decode, revisión, aplicación y reversión sobre un profile.

```bash
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --plan
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --measure --out "${REPORT_JSON}" --exclusive
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --review-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --apply-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --rollback-result "${REPORT_JSON}"
```

`--exclusive` significa que todas las instancias de modelo en estos dispositivos ya se han detenido.

## `tools/calibrate.py` en el directorio de instalación

Propósito: medir ajustes que dependen más de la máquina que del modelo en sí, como la cuota de enlace, el suelo de confianza del borrador, el número de hilos de expertos en CPU y el ritmo de adaptación de la caché de expertos. Solo imprime sugerencias; quien llama decide si escribirlas.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/calibrate.py" "${CONFIG_JSON}"
```

Quiere una ruta de JSON de configuración de ejecución, y no tiene `--help`.

## `${ENGINE_CLI} bench run`

Propósito: ejecutar un benchmark revisable bajo un protocolo fijo o un conjunto serving, y dejar evidencia JSON.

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

El conjunto estándar y el conjunto serving usan convenciones distintas; no mezcles sus números. Antes de compartir resultados, léelos y confirma que se han sustituido los nombres de host y las claves.

## Script de benchmark rápido en el directorio de instalación

Propósito: una comprobación rápida de velocidad. Usa la API HTTP real y cubre conversaciones cortas, prompts de longitud media a larga y sesiones de varios turnos; la concurrencia y los prompts más largos son opcionales. No es un benchmark de protocolo estándar. Usa el nombre de archivo del script del directorio `tools/` de esta máquina.

```bash
"${PYTHON}" "${QUICK_BENCH_PY}" --url "http://${HOST}:${PORT}"
"${PYTHON}" "${QUICK_BENCH_PY}" --config "${CONFIG_JSON}" --clients "${N}" --long
"${PYTHON}" "${QUICK_BENCH_PY}" --compare "${OLDER_RESULT_DIR}"
```

Pon la clave en una variable de entorno; no escribas la clave real en un registro de comandos que se pueda compartir.

## `tools/ab_engine.py` en el directorio de instalación

Propósito: intercalar varios brazos de parámetros bajo la misma configuración.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/ab_engine.py" "${CONFIG_JSON}" "${ARM_A}" "${ARM_B}" --rounds "${ROUNDS}"
```

## `tools/serve_load.py` en el directorio de instalación

Propósito: enviar una ráfaga concurrente a un servicio en marcha y mirar el rendimiento total y la latencia.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/serve_load.py" "http://${HOST}:${PORT}" --clients "${N}" --rounds "${ROUNDS}"
```

El servidor necesita tener activados los slots de lote, o estas peticiones no harán decode juntas de verdad.

## Motor `--gpu-only-full` / `--gpu-stages` / `--stats`

Propósito: ver el suelo de GPU de un solo token y el tiempo por etapa. `--stage-timing` informa solo la cuota de recuento de kernels, no un perfil temporal.

```bash
"${ENGINE_BIN}" --help
# 测量类开关以该引擎 --help 为准；跑完应退出，不要和在线服务抢同一张卡
```

## `--profile` / `--profile-ops` / `--bench-batch` de otro motor

Propósito: ejecutar un perfil de operador o de paso completo, y un barrido de tamaño de lote, en un binario de motor que admita estos interruptores.

```bash
"${ENGINE_BIN_ALT}" --help
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --profile
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --bench-batch "${N}"
```

## `${ENGINE_CLI} topo`

Propósito: medir el cómputo, la VRAM y los enlaces de cada GPU, además del ancho de banda y la latencia entre GPU. No carga un modelo y no cambia ajustes.

```bash
"${ENGINE_CLI}" topo
"${ENGINE_CLI}" topo --json
"${ENGINE_CLI}" topo --no-measure
```

## `${ENGINE_CLI} doctor` / `status` / `monitor`

Propósito: comprobaciones de solo lectura de componentes, telemetría en vivo y actividad de peticiones.

```bash
"${ENGINE_CLI}" doctor --live
"${ENGINE_CLI}" status --url "http://${HOST}:${PORT}" --output json
"${ENGINE_CLI}" monitor --url "http://${HOST}:${PORT}" --once
```

Una dirección remota suele exigir HTTPS. Pon las credenciales en una variable de entorno y apunta `--credential-env` a ella.

## Disciplina de uso

1. Ejecuta primero `--plan` o una sonda de solo lectura, y luego mide de verdad.
2. No mezcles otra carga de GPU durante la medición.
3. Los resultados del ajuste automático siguen debiendo reevaluarse en tu propia carga; los presets de otra máquina no pueden usarse como aceptación.
4. No actives de forma automática elementos con pérdida, ni elementos cuyas respuestas puedan cambiar.
5. Si un ajuste se aplicó lo deciden solo el registro de arranque, los argumentos del proceso y `presets effective`.
6. Si falla, vuelve a la configuración anterior que podía arrancar, o usa `presets undo`.

## Parámetros de características del motor

Los parámetros ajustables de abajo se agrupan por propósito. Los nombres de interruptor no son idénticos entre binarios de motor; mira el `--help` de ese motor antes de cambiar, y mira el registro de arranque después de cambiar. No copies números concretos de ninguna máquina y los trates como objetivo.

Cambia solo una clase cada vez. Antes de aumentar contexto, chunk, concurrencia o caché, comprueba la VRAM y la memoria restantes.

## Contexto y KV

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--max-context` / `--ctx` / `--capacity` | Límite de tokens que el modelo puede recordar de una vez | Una ventana mayor hace crecer juntos el KV y parte del workspace |
| `--kv` | Formato de almacenamiento de KV, como mayor precisión, 8-bit, 4-bit o un formato mixto | Ahorra VRAM; puede cambiar velocidad y calidad, así que mide por separado |
| `--kv-swa` | Formato de KV de la vía de atención de ventana deslizante | Afecta solo a las capas correspondientes; no lo trates como el KV principal |
| `--kv-resident` | Unidades de KV que se dejan en VRAM por capa; el resto puede ir a la memoria del host | Por debajo del contexto actual, el decode puede ralentizarse de forma notable |
| `--kv-grow` | El KV ocupa VRAM solo por la longitud realmente usada | La VRAM ahorrada suele volver a la caché de expertos |
| `--kv-spill-dir` | Directorio donde el KV se escribe en disco | Confirma primero el espacio en disco y la ruta de restauración |
| `--rope-scaling` e interruptores yarn relacionados | Extender el contexto más allá de la longitud de entrenamiento | Vuelve a medir calidad y velocidad |

Para contexto largo, calcula primero la cuenta de KV y luego decide precisión, residencia o una ventana más corta.

## Prefill y tamaño de lote

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--prefill` / `--prefill-chunk` | Tokens de prompt leídos en una pasada | Más grande suele acelerar prompts largos pero usa más VRAM; poder arrancar en un escalón no significa que el siguiente escalón más grande también pueda arrancar |
| `--prefill auto` | Elegir el chunk automáticamente a partir del búfer que se puede prestar ahora | Sigue limitado por la VRAM y la caché de expertos |
| `--prefill-pipe` | En división de capas multi-GPU, dejar que las etapas lean el prompt al mismo tiempo | Una proporción incorrecta ralentiza; mide en esta máquina |
| `--prefill-yield-tokens` | Granularidad de intercalado de lecturas de prompt con decode durante el lote | Solo tiene sentido en servicio concurrente |
| `--prefill-fp8` | Si la vía del prompt usa menor precisión | Puede cambiar los valores numéricos; ejecuta una puerta de calidad |
| `--short-read` | Encaminar texto nuevo muy corto por la ventana de decode | Mira por separado las peticiones cortas y los prompts largos |

Cuando el prefill es lento, confirma primero que no se está recalculando un prefijo reutilizable, y luego cambia chunk y precisión.

## Concurrencia, lotes y planificación

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--batch` / `--slots` / `--parallel` | Número de peticiones que hacen decode a la vez | Cada flujo extra necesita KV y workspace extra; algunos redactores de borradores limitan la concurrencia |
| `--batch-mtp` | Ejecutar también verificación de borrador en cada slot de lote | Necesita capas de borrador y VRAM extra |
| `--batch-groups` | Dividir los slots en varios grupos de pipeline en división de capas multi-GPU | Considéralo solo en despliegue por capas |
| `--pipeline-windows` | Superponer ventanas de verificación entre GPU | La política por defecto varía según el backend; fíate del registro |
| `--max-queue` / `--queue-timeout` del servidor | Longitud de cola y límite de espera | En sobrecarga, mira la cola antes de culpar al modelo |
| `--prefill-yield-tokens` | Ceder a los slots que están haciendo decode cuando se inserta un prompt largo | Afecta al TTFT y al jitter de decode bajo concurrencia |

Juzga las ganancias de concurrencia por el rendimiento agregado y la latencia de cola, no solo por el tok/s de un solo flujo.

## Caché de expertos y estratificación en el host

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--expert-cache` | Número de expertos que se dejan residentes en VRAM, o `auto` | Demasiado pequeño ralentiza; demasiado grande puede expulsar el KV |
| `--expert-cache-per-layer` | Slots de caché por capa en lugar de primero en llegar, primero en servirse | La distribución de aciertos suele ser más razonable con el mismo número de slots |
| `--expert-profile` | Llenar la caché a partir de una tabla precalculada de expertos calientes | La tabla debe coincidir con el modelo y la cuantización actuales |
| `--adapt-every` / `--adapt-swaps` / `--adapt-decay` | Cada cuánto se ajusta la caché, cuántos intercambios cada vez y cómo de rápido decae el calor antiguo | Desactivar la adaptación puede ralentizar de forma notable; intercambiar demasiado a menudo no es necesariamente mejor |
| `--adapt-async` | Ejecutar intercambios adaptativos entre ventanas de verificación | Puede dejar de ser repetible de una ejecución a otra |
| `--pcie-frac` | Qué proporción de expertos fallidos va por el bus a calcularse en la GPU | Si el enlace es lento o la CPU es rápida, una proporción demasiado alta es más lenta |
| `--resident-experts` / `--mmap-experts` | Política de residencia o mapeo de expertos en máquinas con poca memoria | Las vías fría y caliente difieren; mídelas por separado |
| `--ram-keep-gib` | Memoria que se deja al sistema | Demasiado poca empuja la máquina al intercambio |
| `--cpu-ffn` / `--host-selector` | Mover parte del cómputo a la CPU | Puede ganar un chunk mayor, pero el decode o el prefill pueden ralentizarse |

Lista primero la cuenta: pesos residentes + caché de expertos + KV + workspace + margen.

## Decodificación especulativa y borradores

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--draft` / `--drafting` | Origen del borrador: predicción multicapa integrada, un modelo de borrador externo, o desactivado | Desactivarlo ahorra VRAM; el decode suele ser más lento |
| `--spec` / `--draft-k` | Cuántos tokens adivinar en cada ventana de verificación | Una ventana mayor no siempre es mejor; si la longitud de aceptación no basta, se vuelve más lento |
| `--spec-min-p` / `--draft-conf` | Cuán seguro debe estar un borrador antes de alargar la ventana | Debe calibrarse en esta máquina; no copies de otra máquina |
| `--mtp` | Si cargar borradores de predicción multicapa | Puede desactivarse cuando la VRAM o la memoria están justas |
| `--suffix-draft` / `--suffix` | Buscar sufijos reutilizables en el texto que ya ha aparecido | Las cargas de edición repetida tienen más probabilidad de beneficiarse |
| `--lookup-chain` | Añadir un borrador de búsqueda después del borrador | Desactivado por defecto; mide por separado tras activarlo |
| `--spec-long-ctx` | Usar una ventana de borrador más corta cuando el prompt es muy largo | Informa por separado el contexto largo y las conversaciones cortas |

La tasa de aceptación varía con el contenido. Al comparar, informa tanto tok/s como aceptaciones por paso.

## Pool de CPU y colocación de hilos

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--pool-workers` | Número de hilos de expertos en CPU | Superar el número que el propio motor eligió suele ser más lento |
| `--pool-affinity` | Vincular hilos a todos los núcleos, a los de rendimiento o a automático | En máquinas big.LITTLE, una vinculación incorrecta ralentiza toda la ventana |
| `--pool-cores` | Fijar trabajadores a procesadores lógicos concretos | Experimental; desactivado por defecto |
| `--host-core` | Colocar el hilo de control en el primer o el último núcleo físico | Solo mueve la colocación de hilos, para evitar agrupación de interrupciones |
| `--aux-cpus` | Qué núcleos usan los hilos auxiliares | No compitas con los trabajadores por el mismo núcleo físico |

Estos parámetros normalmente no cambian la respuesta, pero sí cambian la velocidad. En CPU mixtas, mide en esta máquina en particular.

## Reserva y elasticidad de VRAM

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--vram-reserve-mib` | VRAM que se deja para otros programas, grafos y la cabeza de salida | Demasiado poca facilita que el escritorio u otros procesos agoten la VRAM tras el arranque |
| `--vram-elastic` | Devolver parte de la VRAM entre peticiones | Necesita soporte del lado del servidor |
| `--gpu` / `--gpus` / `--gpu-roles` | Qué GPU usar, y cuáles son principales o auxiliares | En multi-GPU, mira primero la topología y luego decide división por capas o de expertos |
| `--split-engine` | Si activar el motor de división entre GPU | Si no está soportado, el registro de arranque explicará el motivo |

## Reutilización de sesión y caché de prompt

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--prompt-cache` | Cuántos puntos de control de sesión conservar entre peticiones | Optimiza la reapertura, no la velocidad por token en estado estable |
| `--prompt-cache-every` | Guardar otro punto de control cada N tokens de un prompt largo | Demasiado denso usa memoria; demasiado disperso recalcula más al retroceder |
| `--prompt-cache-spread` | Puntos de control más densos cerca del final de la sesión | Encaja con clientes que reescriben a menudo el historial más reciente |
| `--conversation-cache-mib` / `--conversation-cache-slots` | Presupuesto de memoria y número de slots para sesiones aparcadas | Las peticiones cortas pueden expulsar slots de sesiones largas |
| `--conversation-cache-min-tokens` | Cuán larga debe ser una sesión antes de aparcarla | Evita que las peticiones cortas ocupen slots |

Antes de restaurar, comprueba que coinciden el modelo, la cuantización y el contexto.

## Visión y multimodal

| Parámetro | Función | Qué vigilar al ajustar |
|---|---|---|
| `--vision` / `--vision-mode` | Si leer imágenes, y si el codificador está en CPU o GPU | El módulo de visión usa VRAM y puede forzar un chunk o un contexto más pequeños |
| `--mmproj` / `--mmproj-ram` | Ruta de pesos de proyección, y si mantenerlos en memoria | Tras cambiar la colocación, vuelve a medir la VRAM de arranque |

## Interruptores con pérdida o que cambian la respuesta

Estos deben permanecer desactivados por defecto; tras activarlos, ejecuta una puerta de calidad aparte:

- Omitir expertos poco usados o la cola de enrutado
- Aproximaciones de prompt largo más rápidas que no garantizan identidad bit a bit
- Políticas de caché que cambian la colocación y por tanto pueden invertir tokens candidatos cercanos
- Conjuntos de kernels rápidos preparados para velocidad

El ajuste automático prueba algunos de estos solo cuando se permite de forma explícita.

## Cómo cambiar y cómo confirmar

```bash
# 看该引擎实际接受哪些开关
"${ENGINE_BIN}" --help

# 看启动后真正生效的参数
# 以进程命令行、启动日志和 /metrics 为准
```

Si el servicio se lanza desde un JSON de configuración de ejecución, cambia los campos correspondientes del JSON, reinicia y luego comprueba el registro. El `launch --set KEY=VALUE` del plano de control puede cambiar interruptores de entorno de la tabla avanzada; los nombres exactos de las claves siguen la ayuda de esa versión.

Si un parámetro se aplicó no lo decide “el valor que pretendías poner”.

## Notas

- Cambia solo una variable cada vez y conserva una copia de la configuración original.
- Las descargas de archivos grandes deben mostrar progreso y usar un método reanudable; un archivo temporal disperso no puede tratarse como un prefijo completado.
- Al detener un proceso de descarga o de prueba, opera por PID, para evitar que una coincidencia amplia mate la sesión actual.
- Si una configuración se aplicó lo deciden solo el registro de arranque, los argumentos del proceso y `/metrics`, no “el valor que pretendías poner”.
- Escribe las diferencias dentro del rango de ruido como “no demostrado”; no las escribas como mejora ni como equivalentes.
- Las optimizaciones con pérdida permanecen desactivadas por defecto y ejecutan una puerta de calidad aparte.

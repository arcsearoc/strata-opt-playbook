---
name: optimization-playbook
description: Manuel général de réglage des services d’inférence. Couvre le gel de la ligne de base, la classification des goulets, les expériences à une seule variable, le basculement de service, le diagnostic de téléchargement et de démarrage, ainsi que le réglage, les benchmarks, les balayages de paramètres et les paramètres de fonctionnalités réglables fournis par le moteur. À utiliser lorsque l’utilisateur veut déployer ou optimiser un service d’inférence local, améliorer decode/prefill, diagnostiquer des problèmes d’API/VRAM/contexte, ou commencer un réglage systématique.
---

# Manuel d’optimisation

N’importe qui peut commencer à régler sur sa propre machine avec cette skill. Vérifiez d’abord l’état réel, puis changez un seul élément ; les chiffres doivent être remesurés sur cette machine.

Consultez dans cet ordre :

1. Flux de réglage
2. Vérifier d’abord l’état réel
3. Modèles de commandes
4. Principes de basculement de service
5. Diagnostic
6. Méthodes de réglage
7. Outils fournis par le moteur
8. Paramètres de fonctionnalités du moteur
9. Notes

## Quand l’utiliser / quand ne pas l’utiliser

- **Utiliser** : déployer, redémarrer ou changer le modèle d’un service d’inférence local ou LAN ; optimiser decode / prefill / TTFT / VRAM ; diagnostiquer les échecs d’API, le dépassement de contexte, les téléchargements interrompus et problèmes similaires ; appeler les outils de réglage, de benchmark et de balayage fournis par le moteur.
- **Ne pas utiliser** : entraînement ou fine-tuning ; prendre les scores d’un autre environnement comme objectif de votre propre machine ; changer plusieurs paramètres d’affilée avant d’avoir enregistré une ligne de base.

## Mode d’emploi

1. Placez ce fichier là où l’Agent peut le lire, ou décompressez le zip / `.skill` et lisez le `SKILL.md` qu’il contient.
2. Consultez dans ce fichier le sujet correspondant : flux de réglage, modèles de commandes, diagnostic, méthodes de réglage, outils fournis par le moteur, paramètres de fonctionnalités du moteur.
3. Hôtes, chemins, ports, noms de modèle et clés de toutes les commandes sont des espaces réservés ; remplacez-les par vos propres valeurs avant d’exécuter.
4. Placez clés, mots de passe et jetons uniquement dans des variables d’environnement ou un fichier local de secrets. Ne les écrivez pas dans la skill, dans des extraits de journal ni dans les réponses du chat.

## Flux de réglage

Copiez et suivez :

```
- [ ] 1. 记录现场：引擎版本、模型与量化、上下文、KV、投机、功耗、驱动、并发、冷/暖
- [ ] 2. 冻结基线：同一负载至少重复测量，得到噪声范围
- [ ] 3. 分类瓶颈：单流 decode、并发、prefill/TTFT、显存墙、启动恢复
- [ ] 4. 选杠杆：配置 → 调度 → 内存/量化 → 内核
- [ ] 5. 单变量 A/B：同会话交错，保留回滚路径
- [ ] 6. 过门：正确性/质量不掉，收益超出噪声
- [ ] 7. 写回：生效参数以启动日志和实际产物为准
```

## 1. Geler la ligne de base

Enregistrez ces champs. S’il en manque un, complétez-le avant de changer quoi que ce soit :

- Versions du moteur et des composants
- Modèle, quantification, et si le chemin des poids est complet
- Limite de contexte, précision KV et politique de résidence
- Configuration de spéculation / brouillon
- Chunk de prefill ou taille de lot équivalente
- Classe de modèle GPU, pilote, limite de puissance, et si le bureau ou d’autres processus occupent la VRAM
- Mémoire système, et si le disque est celui qui contient le modèle et le spill
- Charge : longueur du prompt, longueur de sortie, froid/chaud, concurrence, réflexion activée/désactivée, type de corpus

La ligne de base doit inclure au moins :

| Métrique | Comment mesurer |
|---|---|
| decode tok/s | Longueur de sortie fixe ; ignorer le premier démarrage à froid |
| prefill tok/s / TTFT | Prompt à froid avec `reused=0` |
| VRAM de pic | Indiquer s’il s’agit de toute la GPU ou du processus |
| Qualité | Comparaison appariée sur un jeu de tâches ou des prompts fixes |

Répétez la même configuration pour obtenir la plage de bruit. Toute « amélioration » ultérieure doit dépasser cette plage.

## 2. Classer le goulet

| Charge | Que regarder d’abord |
|---|---|
| decode à flux unique | Bande passante des poids, hits d’experts, longueur d’acceptation du brouillon, surcoût de lancement par token |
| Concurrence | Si le débit agrégé monte avec le nombre de flux ; si l’ordonnancement et la relecture du graphe restent en attente |
| prefill / TTFT | Chunk, coût d’attention et de déquantification, si un préfixe déjà existant est recalculé |
| Mur de VRAM | Si poids + KV + workspace + cache sont pleins |
| Démarrage / restauration | Temps de prefill à froid contre temps de chargement du cache |

Traitez d’abord les éléments à forte part et à faible risque.

## 3. Ordre des leviers

1. **Configuration** : contexte, chunk, fenêtre spéculative, capacité de cache, interrupteur de réflexion, limite de puissance
2. **Ordonnancement et runtime** : lots, capture de graphe, masquage des attentes
3. **Données et mémoire** : quantification, hiérarchisation KV, cache d’experts, spill de session
4. **Kernels** : seulement lorsque les couches ci-dessus sont épuisées et qu’il existe un critère bit à bit ou de qualité

Si le moteur de cette machine fournit un réglage automatique ou une calibration, utilisez d’abord `--plan` pour voir les candidats, puis mesurez ; le résultat doit encore être retesté avec ce flux. Les programmes sont dans « Outils fournis par le moteur » ; les paramètres, dans « Paramètres de fonctionnalités du moteur ».

Si le gain attendu est inférieur au bruit, n’ouvrez pas l’élément.

## 4. Discipline expérimentale

- Même session, comparaison entrelacée
- Réinitialisez l’état pour chaque bras ; ne mélangez pas d’autre charge pendant la mesure
- Répétez de bout en bout au moins plusieurs fois ; rapportez la médiane et la dispersion
- Après un changement, utilisez le journal de démarrage pour confirmer que le paramètre a vraiment pris effet
- En cas d’échec, revenez immédiatement à la configuration de ligne de base

## 5. Acceptation

- Le gain de performance dépasse le bruit
- Les éléments sans perte produisent la même sortie ; les éléments avec perte ne montrent pas de régression claire de qualité
- Le service peut encore démarrer, et l’API renvoie un succès
- La documentation indique les conditions applicables et la méthode de retour arrière

Si deux tours consécutifs ne montrent aucun gain significatif, arrêtez cette direction et passez au goulet suivant de plus forte part.

## Vérifier d’abord l’état réel

```bash
# 服务与 GPU
systemctl is-active <service-a> <service-b>
nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader

# OpenAI 兼容接口
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"
```

Confirmez : quel service tourne, l’`id` du modèle, `context_length`, la VRAM restante et la limite de puissance. Le nom de modèle saisi par le client doit être égal à l’`id` du serveur ; ne saisissez pas le nom du fichier de poids.

## Modèles de commandes

Remplacez `${...}` par vos propres valeurs. N’écrivez pas de mots de passe dans un texte d’historique de commandes partageable ; préférez une connexion par clé ou des variables d’environnement.

## Se connecter et inspecter l’état réel

```bash
ssh "${SSH_USER}@${HOST}" 'hostname; nvidia-smi --query-gpu=name,memory.used,memory.total,power.limit --format=csv,noheader; free -h'
ssh "${SSH_USER}@${HOST}" 'systemctl is-active <service>; systemctl is-enabled <service>; ss -lntp | grep "${PORT}"'
```

## Lire la configuration et les journaux

```bash
ssh "${SSH_USER}@${HOST}" 'systemctl cat <service>'
ssh "${SSH_USER}@${HOST}" 'python3 -m json.tool "${CONFIG_JSON}"'
ssh "${SSH_USER}@${HOST}" 'tail -n 80 "${LOG_FILE}"'
```

Lors de la lecture du JSON, retirez d’abord les champs secrets avant de l’afficher.

## Démarrer, arrêter et basculer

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

Valeur par défaut au démarrage :

```bash
sudo systemctl enable <default-service>
sudo systemctl disable <standby-service>
```

## Acceptation de l’API

```bash
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/v1/models"
curl -sS -H "Authorization: Bearer ${API_KEY}" "http://${HOST}:${PORT}/metrics"

curl -sS "http://${HOST}:${PORT}/v1/chat/completions" \
  -H "Authorization: Bearer ${API_KEY}" \
  -H "Content-Type: application/json" \
  -d '{"model":"'"${MODEL_ID}"'","messages":[{"role":"user","content":"ping"}],"max_tokens":32}'
```

Une mauvaise clé doit échouer ; la bonne clé doit renvoyer 200, et `model` doit être égal à l’id du serveur.

## Télécharger les poids

```bash
# 进度可见、可续传
curl -C - -L --fail --retry 8 --retry-all-errors \
  -o "${MODEL_DIR}/${WEIGHT_FILE}" \
  "${DOWNLOAD_URL}"

# 完成后核对大小
stat -c%s "${MODEL_DIR}/${WEIGHT_FILE}"
```

Si le téléchargeur crée un fichier temporaire creux, confirmez d’abord que ce qui a été téléchargé est un préfixe contigu, puis décidez si la reprise est sûre.

## Changement d’une seule variable

```bash
cp "${CONFIG_JSON}" "${CONFIG_JSON}.bak"
# 只改一个字段，例如上下文、chunk 或某个环境开关
sudo systemctl restart <service>
# 用日志和 /metrics 确认新值已生效，再测基线同一负载
```

## Puissance et état de l’hôte

```bash
nvidia-smi --query-gpu=power.limit,power.draw,clocks.sm --format=csv
# 仅在用户明确要求时调整
sudo nvidia-smi -pl "${POWER_LIMIT_W}"
```

Après le réglage, remesurez la même charge de ligne de base et confirmez que le service renvoie encore un succès.

## Points d’entrée de réglage fournis par le moteur

Remplacez `${ENGINE_CLI}`, `${ENGINE_BIN}` et `${CONTROL_DIR}` par les chemins réels de cette machine. Exécutez d’abord `--help` ; n’appelez pas une sous-commande qui n’est pas listée.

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

Les détails complets sont dans « Outils fournis par le moteur ». Le sens des paramètres est dans « Paramètres de fonctionnalités du moteur ».

## Principes de basculement de service

Sur la même GPU et le même port, en général un seul service d’inférence peut tourner.

1. Arrêtez le service actuel.
2. Attendez que la VRAM descende au seuil d’inactivité.
3. Démarrez le service cible.
4. Interrogez `/v1/models` jusqu’au succès.
5. Si vous devez changer la valeur par défaut au démarrage, changez alors enable/disable ; un basculement temporaire ne doit pas modifier le démarrage automatique sauf demande explicite de l’utilisateur.

Les commandes sont dans « Modèles de commandes » ci-dessus.

## Diagnostic

1. Si le processus est actif, si le port écoute, et s’il n’est lié qu’au loopback.
2. Si la clé d’API correspond au serveur ; une mauvaise clé doit renvoyer 401.
3. Si l’id du modèle correspond.
4. Si la requête dépasse le contexte ; la plupart des moteurs ne tronquent pas automatiquement.
5. Si les journaux montrent un OOM, un téléchargement interrompu, ou un problème de proxy ou de DNS.
6. Si le Host du proxy inverse ou du tunnel est dans la liste d’autorisation.

Cherchez par symptôme ; ne changez pas les paramètres en premier.

## Le service est injoignable

1. Si le processus existe et si le port écoute.
2. Si l’adresse d’écoute est `0.0.0.0` ou seulement `127.0.0.1`. Lorsque l’accès LAN échoue, vérifiez ceci en premier.
3. Si le pare-feu local, le proxy inverse ou le tunnel redirigent vers le bon port.
4. Si le Host de la requête est dans la liste d’autorisation du service ; un domaine de tunnel absent de la liste donne souvent 403.

## 401 / la clé ne prend pas effet

1. Si la clé du client correspond à la configuration du serveur.
2. Si après un redémarrage l’ancienne configuration ou les anciennes variables d’environnement sont encore lues.
3. Si une nouvelle clé générée automatiquement a écrasé l’ancienne clé que le client utilise encore.
4. Testez une fois avec la bonne clé et une fois avec une mauvaise clé avant de changer la configuration.

## 404 / modèle introuvable

Le nom de modèle du client doit être égal à l’`id` renvoyé par `/v1/models`. Le nom du fichier de poids, le nom d’affichage et le suffixe de quantification peuvent tous différer de l’id du serveur. Le service lui-même peut être sain.

## 400 / dépassement de contexte

Lorsque le nombre de tokens de la requête plus la longueur de génération réservée dépasse la fenêtre, le moteur peut rejeter la requête au lieu de la tronquer. Traitez cela en raccourcissant la session, en ouvrant une nouvelle conversation, ou, si la VRAM le permet, en relevant la limite de contexte puis en remesurant vitesse et VRAM.

## Échec de démarrage ou OOM

1. Arrêtez d’abord les autres services qui occupent la même GPU, et confirmez que la VRAM a été libérée.
2. Baissez le contexte, le chunk, la concurrence ou l’usage du module de vision, puis redémarrez.
3. Avant d’augmenter le chunk ou le contexte, regardez la VRAM libre ; pouvoir démarrer ne signifie pas qu’une requête en régime permanent ne fera pas d’OOM.
4. Après un échec, revenez à la configuration précédente qui pouvait démarrer.

## Téléchargement lent, interruption ou fausse fin

1. Vérifiez si le proxy, le DNS et le miroir sont joignables.
2. Reprenez avec une méthode qui prend en charge Range, et vérifiez le nombre d’octets cible.
3. La « taille logique » d’un fichier creux peut être bien plus grande que le préfixe réellement téléchargé ; ne reprenez pas à partir de cette taille.
4. Le téléchargement doit afficher la progression ; une fois terminé, vérifiez la taille, puis démarrez le service.

## La vitesse chute soudainement

1. Confirmez que le modèle, le contexte, le chunk, la spéculation et la puissance actuels correspondent à la ligne de base.
2. Vérifiez si une configuration de milieu de test tourne ; la fenêtre affichée par l’interface web ou l’API peut avoir été changée temporairement.
3. Vérifiez si le taux de hits du cache d’experts/préfixes a baissé.
4. Rapportez séparément les prompts longs et les conversations courtes ; ne les mélangez pas en un seul tok/s.

## Le service par défaut est incorrect après un basculement

Un basculement temporaire et la valeur par défaut au démarrage sont deux choses distinctes. Le script de basculement n’est responsable que de ce démarrage ; après redémarrage, c’est toujours l’unité activée qui décide. Après avoir changé la valeur par défaut, vérifiez à la fois `is-enabled` et `is-active`.

## Méthodes de réglage

Ce sont des méthodes, pas une recette pour une machine donnée. Remesurez chaque point sur votre propre matériel, modèle et charge.

## Décodage spéculatif

S’applique lorsque : le decode à flux unique est limité par la lecture des poids, et qu’un rédacteur de brouillons utilisable est disponible.

Calculez d’abord, puis réglez :

```
S ≈ A / (1/TE + d)
```

- `A` : longueur moyenne d’acceptation
- `TE` : efficacité de vérification par rapport à la ligne de base
- `d` : coût du brouillon par rapport à un passage avant ordinaire

Si `A` n’est pas assez grand, un brouillon plus long sera plus lent. Le taux d’acceptation varie avec le contenu : le texte structuré ou le code est en général plus élevé ; le texte libre, plus bas. Lorsque vous comparez deux moteurs, rapportez à la fois tok/s et les acceptations par pas.

La vérification avec perte est désactivée par défaut ; après l’avoir activée, exécutez une porte de qualité séparée.

## Peu de VRAM et cache d’experts

Lorsqu’un MoE ou un grand modèle n’a pas assez de VRAM, préférez garder sur le périphérique les experts ou poids chauds et placer les données froides dans la mémoire hôte.

Listez d’abord le bilan : poids résidents + cache d’experts + KV + workspace + marge de runtime. Un cache plus grand n’est pas toujours meilleur ; évincer le KV ou le workspace ralentit ou provoque un OOM.

Sous prompts courts et forte concurrence, la hiérarchisation hôte peut devenir plus lente ; mesurez ces cas séparément.

## Précision KV et contexte long

Lorsque le contexte grandit, le KV heurte souvent d’abord le mur de VRAM. Baisser la précision KV ou placer une partie du KV dans la mémoire hôte peut gagner de la capacité.

Les coûts habituels sont :

- Le prefill peut devenir plus lent
- Les prompts courts peuvent ne pas en bénéficier
- La qualité nécessite une vérification appariée

N’écrivez pas « combien de VRAM a été économisée » directement comme « de combien c’est devenu plus rapide ».

## Prefill

Lorsque le prefill est lent, essayez dans cet ordre :

1. Confirmez qu’un préfixe réutilisable n’est pas en train d’être recalculé
2. Ajustez le chunk ou la taille de lot équivalente
3. Vérifiez si la précision de prefill ou l’interrupteur de kernel dédié a vraiment pris effet
4. Vérifiez si le mur de puissance et les fréquences sont limités
5. Seulement ensuite, envisagez de changer les kernels

Confirmez la VRAM avant d’augmenter le chunk. Pouvoir démarrer à un palier ne signifie pas que le palier suivant plus grand pourra aussi démarrer.

## Réutilisation et restauration de session

Lorsqu’une longue session est rouverte à plusieurs reprises, préférez réutiliser un préfixe déjà calculé, ou écrire tout l’état sur disque et le restaurer. Cela raccourcit le démarrage à froid ; cela n’augmente pas la vitesse par token en régime permanent.

Avant la restauration, vérifiez que le modèle, la quantification, le contexte et le préfixe correspondent ; s’ils ne correspondent pas, revenez à un démarrage à froid.

## Conventions de mesure

- Rapportez decode, prefill et TTFT séparément
- Rapportez séparément le démarrage à froid et les hits de cache
- Rapportez séparément la réflexion activée et désactivée
- Ne comparez pas directement des chiffres de contextes, de quantifications ou de niveaux de concurrence différents
- Les chiffres d’autres environnements ne sont qu’une référence ; l’acceptation se fonde sur une remesure sur cette machine

## Anti-motifs

- Changer des paramètres sans ligne de base
- Changer plusieurs éléments à la fois, de sorte que le résultat ne peut pas être attribué
- Comparer des valeurs absolues d’un jour à l’autre
- Déclarer un gain alors que la configuration n’a pas pris effet
- Utiliser un microbenchmark à la place d’une mesure de bout en bout
- Prendre les scores d’une autre GPU ou d’un autre moteur comme votre propre ligne d’acceptation
- Abandonner le chemin de retour arrière pour une fenêtre plus grande ou plus de vitesse

## Outils fournis par le moteur

Ce sont les points d’entrée de mesure, de balayage et de calibration fournis avec le moteur d’inférence installé sur cette machine. Confirmez que la version actuellement installée fournit vraiment la commande avant de l’exécuter. Ne supposez pas que chaque installation a le même jeu de points d’entrée. Remplacez chiffres, chemins, ports et noms de modèle par vos propres espaces réservés.

Avant le réglage, arrêtez le service qui occupe la même GPU, ou confirmez que l’outil décharge lui-même le modèle. Placez les clés uniquement dans des variables d’environnement ; ne les écrivez pas dans le texte de commande.

## Comment confirmer quels points d’entrée cette machine possède

```bash
"${ENGINE_CLI}" --help
"${ENGINE_CLI}" tune --help
"${ENGINE_CLI}" bench --help
"${ENGINE_BIN}" --help
```

`${ENGINE_CLI}` est la commande du plan de contrôle ; `${ENGINE_BIN}` est le binaire du moteur. Si une sous-commande n’est pas dans l’aide, ne supposez pas qu’elle existe.

## `${ENGINE_CLI} tune auto`

Objet : exécuter des mesures entrelacées à une seule variable sur la configuration actuelle, ne conserver que les gains qui dépassent le bruit, et enregistrer le résultat comme preset. Si les réglages actuels sont déjà les plus rapides, ne change rien.

```bash
# 先看会试什么、大约多久，不启动测量
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --plan

# 快速模式；thorough 更久，确认轮次更多
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode quick --use chat
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --mode thorough --use coding

# 按并发负载评判；只测不存
"${ENGINE_CLI}" tune auto "${TUNE_TARGET}" --concurrency "${N}" --no-save
```

Interrupteurs courants :

- `--goal speed|room|room:${MIB}` : viser la vitesse, ou laisser de la VRAM libre
- `--leave-ram ${PERCENT}` : laisser de la mémoire système libre
- `--allow-small-differences` : autoriser les éléments dont les réponses peuvent différer légèrement
- `--allow-not-repeatable` : autoriser les éléments qui ne sont pas entièrement répétables d’une exécution à l’autre
- `--time ${MINUTES}` : limiter la durée
- `--output json` : pour lecture par des scripts

`${TUNE_TARGET}` peut être un nom de modèle installé, un profile enregistré, ou un JSON de configuration d’exécution.

## `${ENGINE_CLI} tune report`

Objet : lire le grand livre du dernier `tune auto` : pourquoi chaque élément a été retenu ou rejeté, et quel était le seuil de bruit.

```bash
"${ENGINE_CLI}" tune report
"${ENGINE_CLI}" tune report --output json
```

## `${ENGINE_CLI} presets`

Objet : gérer les presets enregistrés par `tune auto`. Au démarrage, ils sont superposés à la configuration d’exécution.

```bash
"${ENGINE_CLI}" presets list
"${ENGINE_CLI}" presets status "${TUNE_TARGET}"
"${ENGINE_CLI}" presets effective "${TUNE_TARGET}"
"${ENGINE_CLI}" presets apply "${PRESET_NAME}"
"${ENGINE_CLI}" presets recheck "${PRESET_NAME}" "${TUNE_TARGET}"
"${ENGINE_CLI}" presets undo "${PRESET_NAME}"
"${ENGINE_CLI}" presets off "${TUNE_TARGET}"
```

`effective` montre « les valeurs que ce démarrage exécutera vraiment », pas les valeurs que le fichier de configuration a l’intention d’écrire. `recheck` est une vérification courte pour confirmer si le preset est encore aussi rapide.

## `${ENGINE_CLI} launch --tune`

Objet : exécuter un réglage rapide ou approfondi dans le cadre d’un démarrage guidé.

```bash
"${ENGINE_CLI}" launch --model "${MODEL_NAME}" --tune quick --no-tui
"${ENGINE_CLI}" launch --preset "${PRESET_NAME}" --retune --no-tui
```

`--tune skip` signifie ne pas régler cette fois.

## `${ENGINE_CLI} tune plan` / `tune run`

Objet : exécuter un balayage borné sur les interrupteurs propres au moteur. `plan` explique seulement ce qui sera cherché et pourquoi quelque chose n’est pas cherché ; `run` mesure la ligne de base et les candidats et écrit un rapport.

```bash
"${ENGINE_CLI}" tune plan \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation

"${ENGINE_CLI}" tune run \
  --engine "${ENGINE_BIN}" --backend "${BACKEND}" --model "${MODEL_ID}" \
  --objective generation --mode protocol \
  --prompt-tokens "${PROMPT_TOKENS}" --max-new "${MAX_NEW}"
```

`--objective` peut être `generation`, `prefill` ou `latency`. `--mode api` utilise la vraie API HTTP pour confirmer ce que l’utilisateur attend réellement ; `--mode protocol` est moins cher et adapté au balayage de candidats. `--hold` peut figer une dimension pour qu’elle ne soit pas cherchée.

## `${ENGINE_CLI} tune apply` / `tune rollback`

Objet : n’écrire la configuration qu’après avoir relu le rapport de balayage ; `rollback` restaure la configuration d’avant l’application.

```bash
"${ENGINE_CLI}" tune status "${JOB_ID}"
"${ENGINE_CLI}" tune apply "${JOB_ID}" --config "${CONFIG_JSON}" --model-path "${MODEL_PATH}"
"${ENGINE_CLI}" tune rollback "${APPLICATION_ID}"
```

S’il n’y a pas eu de relecture, si l’identité ne correspond pas, ou si le balayage est incomplet, apply doit refuser d’écrire.

## `${ENGINE_CLI} engine calibrate`

Objet : exécuter une prévérification en lecture seule, un balayage decode, une relecture, une application et un retour arrière sur un profile.

```bash
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --plan
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --measure --out "${REPORT_JSON}" --exclusive
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --review-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --apply-result "${REPORT_JSON}"
"${ENGINE_CLI}" engine calibrate --profile "${PROFILE}" --rollback-result "${REPORT_JSON}"
```

`--exclusive` signifie que toutes les instances de modèle sur ces périphériques ont déjà été arrêtées.

## `tools/calibrate.py` dans le répertoire d’installation

Objet : mesurer des réglages qui dépendent davantage de la machine que du modèle lui-même, comme la part de lien, le plancher de confiance du brouillon, le nombre de threads d’experts CPU et le rythme d’adaptation du cache d’experts. Il n’imprime que des suggestions ; l’appelant décide s’il les écrit.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/calibrate.py" "${CONFIG_JSON}"
```

Il attend un chemin de JSON de configuration d’exécution, et il n’a pas de `--help`.

## `${ENGINE_CLI} bench run`

Objet : exécuter un benchmark relisible sous un protocole fixe ou une suite serving, et laisser une preuve JSON.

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

La suite standard et la suite serving utilisent des conventions différentes ; ne mélangez pas leurs chiffres. Avant de partager des résultats, lisez-les et confirmez que les noms d’hôte et les clés ont été remplacés.

## Script de benchmark rapide dans le répertoire d’installation

Objet : un contrôle rapide de vitesse. Il utilise la vraie API HTTP et couvre les conversations courtes, les prompts de longueur moyenne à longue et les sessions à plusieurs tours ; la concurrence et les prompts plus longs sont optionnels. Ce n’est pas un benchmark de protocole standard. Utilisez le nom de fichier du script du répertoire `tools/` de cette machine.

```bash
"${PYTHON}" "${QUICK_BENCH_PY}" --url "http://${HOST}:${PORT}"
"${PYTHON}" "${QUICK_BENCH_PY}" --config "${CONFIG_JSON}" --clients "${N}" --long
"${PYTHON}" "${QUICK_BENCH_PY}" --compare "${OLDER_RESULT_DIR}"
```

Placez la clé dans une variable d’environnement ; n’écrivez pas la vraie clé dans un enregistrement de commandes partageable.

## `tools/ab_engine.py` dans le répertoire d’installation

Objet : entrelacer plusieurs bras de paramètres sous la même configuration.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/ab_engine.py" "${CONFIG_JSON}" "${ARM_A}" "${ARM_B}" --rounds "${ROUNDS}"
```

## `tools/serve_load.py` dans le répertoire d’installation

Objet : envoyer une rafale concurrente à un service en cours d’exécution et regarder le débit total et la latence.

```bash
"${PYTHON}" "${CONTROL_DIR}/tools/serve_load.py" "http://${HOST}:${PORT}" --clients "${N}" --rounds "${ROUNDS}"
```

Le serveur doit avoir les slots de lot activés, sinon ces requêtes ne feront pas vraiment de decode ensemble.

## Moteur `--gpu-only-full` / `--gpu-stages` / `--stats`

Objet : voir le plancher GPU d’un seul token et le temps par étape. `--stage-timing` ne rapporte que la part du nombre de kernels, pas un profil temporel.

```bash
"${ENGINE_BIN}" --help
# 测量类开关以该引擎 --help 为准；跑完应退出，不要和在线服务抢同一张卡
```

## `--profile` / `--profile-ops` / `--bench-batch` d’un autre moteur

Objet : exécuter un profil d’opérateur ou de passe complète, et un balayage de taille de lot, sur un binaire de moteur qui prend en charge ces interrupteurs.

```bash
"${ENGINE_BIN_ALT}" --help
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --profile
"${ENGINE_BIN_ALT}" --model "${MODEL_PATH}" --bench-batch "${N}"
```

## `${ENGINE_CLI} topo`

Objet : mesurer le calcul, la VRAM et les liens de chaque GPU, ainsi que la bande passante et la latence entre GPU. Il ne charge pas de modèle et ne change pas les réglages.

```bash
"${ENGINE_CLI}" topo
"${ENGINE_CLI}" topo --json
"${ENGINE_CLI}" topo --no-measure
```

## `${ENGINE_CLI} doctor` / `status` / `monitor`

Objet : contrôles en lecture seule des composants, de la télémétrie en direct et de l’activité des requêtes.

```bash
"${ENGINE_CLI}" doctor --live
"${ENGINE_CLI}" status --url "http://${HOST}:${PORT}" --output json
"${ENGINE_CLI}" monitor --url "http://${HOST}:${PORT}" --once
```

Une adresse distante exige en général HTTPS. Placez les identifiants dans une variable d’environnement et pointez `--credential-env` vers elle.

## Discipline d’usage

1. Exécutez d’abord `--plan` ou une sonde en lecture seule, puis mesurez vraiment.
2. Ne mélangez pas d’autre charge GPU pendant la mesure.
3. Les résultats du réglage automatique doivent encore être retestés sur votre propre charge ; les presets d’une autre machine ne peuvent pas servir d’acceptation.
4. N’activez pas automatiquement les éléments avec perte, ni les éléments dont les réponses peuvent changer.
5. Le fait qu’un réglage ait pris effet n’est décidé que par le journal de démarrage, les arguments du processus et `presets effective`.
6. En cas d’échec, revenez à la configuration précédente qui pouvait démarrer, ou utilisez `presets undo`.

## Paramètres de fonctionnalités du moteur

Les paramètres réglables ci-dessous sont regroupés par objet. Les noms d’interrupteur ne sont pas identiques d’un binaire de moteur à l’autre ; regardez le `--help` de ce moteur avant de changer, et regardez le journal de démarrage après avoir changé. Ne copiez pas des chiffres concrets d’une machine donnée pour les traiter comme objectif.

Ne changez qu’une classe à la fois. Avant d’augmenter le contexte, le chunk, la concurrence ou le cache, vérifiez la VRAM et la mémoire restantes.

## Contexte et KV

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--max-context` / `--ctx` / `--capacity` | Limite de tokens que le modèle peut retenir d’un coup | Une fenêtre plus grande fait croître ensemble le KV et une partie du workspace |
| `--kv` | Format de stockage KV, par exemple plus haute précision, 8-bit, 4-bit ou un format mixte | Économise de la VRAM ; peut changer vitesse et qualité, donc mesurez séparément |
| `--kv-swa` | Format KV de la voie d’attention à fenêtre glissante | N’affecte que les couches correspondantes ; ne le traitez pas comme le KV principal |
| `--kv-resident` | Unités KV gardées en VRAM par couche ; le reste peut aller en mémoire hôte | En dessous du contexte actuel, le decode peut ralentir nettement |
| `--kv-grow` | Le KV n’occupe la VRAM que pour la longueur réellement utilisée | La VRAM économisée revient en général au cache d’experts |
| `--kv-spill-dir` | Répertoire où le KV est écrit sur disque | Confirmez d’abord l’espace disque et le chemin de restauration |
| `--rope-scaling` et interrupteurs yarn associés | Étendre le contexte au-delà de la longueur d’entraînement | Remesurez qualité et vitesse |

Pour un contexte long, calculez d’abord le bilan KV, puis décidez de la précision, de la résidence ou d’une fenêtre plus courte.

## Prefill et taille de lot

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--prefill` / `--prefill-chunk` | Tokens de prompt lus en une passe | Plus grand accélère en général les prompts longs mais utilise plus de VRAM ; pouvoir démarrer à un palier ne signifie pas que le palier suivant plus grand pourra aussi démarrer |
| `--prefill auto` | Choisir le chunk automatiquement à partir du tampon qui peut actuellement être emprunté | Toujours contraint par la VRAM et le cache d’experts |
| `--prefill-pipe` | En découpage de couches multi-GPU, laisser les étapes lire le prompt en même temps | Un mauvais ratio ralentit ; mesurez sur cette machine |
| `--prefill-yield-tokens` | Granularité d’entrelacement des lectures de prompt avec le decode pendant le lot | N’a de sens que pour le service concurrent |
| `--prefill-fp8` | Si la voie du prompt utilise une précision plus basse | Peut changer les valeurs numériques ; exécutez une porte de qualité |
| `--short-read` | Acheminer un texte nouveau très court par la fenêtre de decode | Regardez séparément les requêtes courtes et les prompts longs |

Lorsque le prefill est lent, confirmez d’abord qu’un préfixe réutilisable n’est pas recalculé, puis changez chunk et précision.

## Concurrence, lots et ordonnancement

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--batch` / `--slots` / `--parallel` | Nombre de requêtes qui font du decode en même temps | Chaque flux supplémentaire a besoin de KV et de workspace supplémentaires ; certains rédacteurs de brouillons limitent la concurrence |
| `--batch-mtp` | Exécuter aussi la vérification de brouillon dans chaque slot de lot | Nécessite des couches de brouillon et de la VRAM supplémentaire |
| `--batch-groups` | Découper les slots en plusieurs groupes de pipeline lors d’un découpage de couches multi-GPU | À envisager seulement pour un déploiement en couches |
| `--pipeline-windows` | Superposer les fenêtres de vérification entre GPU | La politique par défaut varie selon le backend ; fiez-vous au journal |
| `--max-queue` / `--queue-timeout` côté serveur | Longueur de file et limite d’attente | En surcharge, regardez la file avant d’accuser le modèle |
| `--prefill-yield-tokens` | Céder aux slots qui font du decode lorsqu’un long prompt est inséré | Affecte le TTFT et le jitter de decode sous concurrence |

Jugez les gains de concurrence par le débit agrégé et la latence de queue, pas seulement par le tok/s d’un flux unique.

## Cache d’experts et hiérarchisation hôte

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--expert-cache` | Nombre d’experts gardés résidents en VRAM, ou `auto` | Trop petit ralentit ; trop grand peut évincer le KV |
| `--expert-cache-per-layer` | Slots de cache par couche plutôt que premier arrivé, premier servi | La distribution des hits est en général plus raisonnable pour le même nombre de slots |
| `--expert-profile` | Remplir le cache à partir d’une table précalculée d’experts chauds | La table doit correspondre au modèle et à la quantification actuels |
| `--adapt-every` / `--adapt-swaps` / `--adapt-decay` | À quelle fréquence le cache est ajusté, combien d’échanges à chaque fois, et à quelle vitesse l’ancienne chaleur décroît | Désactiver l’adaptation peut ralentir nettement ; échanger trop souvent n’est pas forcément mieux |
| `--adapt-async` | Exécuter les échanges adaptatifs entre fenêtres de vérification | Peut ne plus être répétable d’une exécution à l’autre |
| `--pcie-frac` | Quelle part des experts manqués passe par le bus pour être calculée sur la GPU | Si le lien est lent ou le CPU rapide, une part trop élevée est plus lente |
| `--resident-experts` / `--mmap-experts` | Politique de résidence ou de mappage d’experts sur les machines à faible mémoire | Les chemins froid et chaud diffèrent ; mesurez-les séparément |
| `--ram-keep-gib` | Mémoire laissée au système | Trop peu pousse la machine vers le swap |
| `--cpu-ffn` / `--host-selector` | Déplacer une partie du calcul vers le CPU | Peut gagner un chunk plus grand, mais le decode ou le prefill peuvent ralentir |

Listez d’abord le bilan : poids résidents + cache d’experts + KV + workspace + marge.

## Décodage spéculatif et brouillons

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--draft` / `--drafting` | Source du brouillon : prédiction multicouche intégrée, modèle de brouillon externe, ou désactivé | Le désactiver économise de la VRAM ; le decode est en général plus lent |
| `--spec` / `--draft-k` | Combien de tokens deviner dans chaque fenêtre de vérification | Une fenêtre plus grande n’est pas toujours meilleure ; si la longueur d’acceptation ne suffit pas, cela devient plus lent |
| `--spec-min-p` / `--draft-conf` | À quel point un brouillon doit être sûr avant d’allonger la fenêtre | Doit être calibré sur cette machine ; ne copiez pas depuis une autre machine |
| `--mtp` | S’il faut charger les brouillons de prédiction multicouche | Peut être désactivé lorsque la VRAM ou la mémoire est juste |
| `--suffix-draft` / `--suffix` | Chercher des suffixes réutilisables dans le texte déjà apparu | Les charges d’édition répétée ont plus de chances d’en bénéficier |
| `--lookup-chain` | Attacher un brouillon de recherche après le brouillon | Désactivé par défaut ; mesurez séparément après l’avoir activé |
| `--spec-long-ctx` | Utiliser une fenêtre de brouillon plus courte lorsque le prompt est très long | Rapportez séparément le contexte long et les conversations courtes |

Le taux d’acceptation varie avec le contenu. Lors de la comparaison, rapportez à la fois tok/s et les acceptations par pas.

## Pool CPU et placement des threads

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--pool-workers` | Nombre de threads d’experts CPU | Dépasser le nombre choisi par le moteur lui-même est souvent plus lent |
| `--pool-affinity` | Lier les threads à tous les cœurs, aux cœurs de performance, ou à auto | Sur les machines big.LITTLE, une mauvaise liaison ralentit toute la fenêtre |
| `--pool-cores` | Épingler les workers sur des processeurs logiques précis | Expérimental ; désactivé par défaut |
| `--host-core` | Placer le thread de contrôle sur le premier ou le dernier cœur physique | Ne déplace que le placement des threads, pour éviter le regroupement d’interruptions |
| `--aux-cpus` | Quels cœurs utilisent les threads auxiliaires | Ne rivalisez pas avec les workers pour le même cœur physique |

Ces paramètres ne changent en général pas la réponse, mais ils changent la vitesse. Sur les CPU mixtes, mesurez en particulier sur cette machine.

## Réserve et élasticité de VRAM

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--vram-reserve-mib` | VRAM laissée aux autres programmes, aux graphes et à la tête de sortie | Trop peu facilite l’épuisement de la VRAM par le bureau ou d’autres processus après le démarrage |
| `--vram-elastic` | Rendre une partie de la VRAM entre les requêtes | Nécessite un support côté serveur |
| `--gpu` / `--gpus` / `--gpu-roles` | Quelles GPU utiliser, et lesquelles sont principales ou auxiliaires | En multi-GPU, regardez d’abord la topologie, puis décidez du découpage par couches ou par experts |
| `--split-engine` | S’il faut activer le moteur de découpage entre GPU | S’il n’est pas pris en charge, le journal de démarrage en expliquera la raison |

## Réutilisation de session et cache de prompt

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--prompt-cache` | Combien de points de contrôle de session conserver entre les requêtes | Optimise la réouverture, pas la vitesse par token en régime permanent |
| `--prompt-cache-every` | Enregistrer un autre point de contrôle tous les N tokens d’un long prompt | Trop dense utilise de la mémoire ; trop clairsemé recalcule davantage au retour arrière |
| `--prompt-cache-spread` | Points de contrôle plus denses près de la fin de la session | Convient aux clients qui réécrivent souvent l’historique le plus récent |
| `--conversation-cache-mib` / `--conversation-cache-slots` | Budget mémoire et nombre de slots pour les sessions mises de côté | Les requêtes courtes peuvent évincer les slots des longues sessions |
| `--conversation-cache-min-tokens` | Quelle longueur une session doit avoir avant d’être mise de côté | Évite que les requêtes courtes occupent des slots |

Avant la restauration, vérifiez que le modèle, la quantification et le contexte correspondent.

## Vision et multimodal

| Paramètre | Rôle | À surveiller lors du réglage |
|---|---|---|
| `--vision` / `--vision-mode` | S’il faut lire des images, et si l’encodeur est sur CPU ou GPU | Le module de vision utilise de la VRAM et peut forcer un chunk ou un contexte plus petits |
| `--mmproj` / `--mmproj-ram` | Chemin des poids de projection, et s’il faut les garder en mémoire | Après un changement de placement, remesurez la VRAM de démarrage |

## Interrupteurs avec perte ou qui changent la réponse

Ceux-ci doivent rester désactivés par défaut ; après les avoir activés, exécutez une porte de qualité séparée :

- Sauter les experts peu utilisés ou la queue de routage
- Approximations de long prompt plus rapides qui ne garantissent pas l’identité bit à bit
- Politiques de cache qui changent le placement et peuvent donc inverser des tokens candidats proches
- Jeux de kernels rapides préparés pour la vitesse

Le réglage automatique n’essaie certains d’entre eux que lorsque cela est explicitement autorisé.

## Comment changer, et comment confirmer

```bash
# 看该引擎实际接受哪些开关
"${ENGINE_BIN}" --help

# 看启动后真正生效的参数
# 以进程命令行、启动日志和 /metrics 为准
```

Si le service est lancé depuis un JSON de configuration d’exécution, changez les champs correspondants du JSON, redémarrez, puis vérifiez le journal. Le `launch --set KEY=VALUE` du plan de contrôle peut changer les interrupteurs d’environnement de la table avancée ; les noms exacts des clés suivent l’aide de cette version.

Le fait qu’un paramètre ait pris effet n’est pas décidé par « la valeur que vous aviez l’intention de définir ».

## Notes

- Ne changez qu’une variable à la fois, et conservez une sauvegarde de la configuration d’origine.
- Les téléchargements de gros fichiers doivent afficher la progression et utiliser une méthode reprenable ; un fichier temporaire creux ne peut pas être traité comme un préfixe terminé.
- Lorsque vous arrêtez un processus de téléchargement ou de test, opérez par PID, pour éviter qu’une correspondance trop large ne tue la session actuelle.
- Le fait qu’une configuration ait pris effet n’est décidé que par le journal de démarrage, les arguments du processus et `/metrics`, pas par « la valeur que vous aviez l’intention de définir ».
- Écrivez les écarts dans la plage de bruit comme « non prouvé » ; ne les écrivez pas comme une amélioration ni comme équivalents.
- Les optimisations avec perte restent désactivées par défaut, et exécutent une porte de qualité séparée.

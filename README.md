<p align="center">
  <img src="logo.png" alt="Strata Opt Playbook" width="128">
</p>

# strata-opt-playbook

A tuning playbook for locally deployed large language models, written for Strata and similar inference engines. It covers local inference service deployment, decode / prefill, VRAM and context troubleshooting, and the engine's built-in tuning tools. The source document is English `SKILL.md`, with full translations in Simplified Chinese, Spanish, Hindi, Arabic, Bengali, Portuguese, Russian, Japanese, and French. All languages ship in a single package.

## Contents

- Freeze a baseline, classify bottlenecks, and run single-variable experiments
- Switch services, and troubleshoot downloads and startup
- Use the engine's built-in tuning, benchmarks, and parameter sweeps
- Adjust feature parameters

Hosts, paths, ports, model names, and keys in the commands are placeholders. Replace them with your own values before running.

## Languages

| Language | Path |
|---|---|
| English (source) | `skills/optimization-playbook/SKILL.md` |
| Simplified Chinese | `skills/optimization-playbook/locales/zh-CN/entry.md` |
| Español | `skills/optimization-playbook/locales/es/entry.md` |
| हिन्दी | `skills/optimization-playbook/locales/hi/entry.md` |
| العربية | `skills/optimization-playbook/locales/ar/entry.md` |
| বাংলা | `skills/optimization-playbook/locales/bn/entry.md` |
| Português | `skills/optimization-playbook/locales/pt/entry.md` |
| Русский | `skills/optimization-playbook/locales/ru/entry.md` |
| 日本語 | `skills/optimization-playbook/locales/ja/entry.md` |
| Français | `skills/optimization-playbook/locales/fr/entry.md` |

## Packages

`tools/build.sh` packs the whole skill directory — source plus every locale — into a single `dist/vX.Y.Z/strata-opt-playbook-X.Y.Z.zip`. The `.skill` file is a byte-identical rename of the zip.

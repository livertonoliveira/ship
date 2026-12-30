<p align="center">
  <img src="https://raw.githubusercontent.com/livertonoliveira/ship/main/docs/assets/logo.png" alt="Ship" height="96">
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Claude_Code-Slash_Commands-7C3AED?style=for-the-badge" alt="Claude Code">
  <img src="https://img.shields.io/badge/Stack-Agnostic-10B981?style=for-the-badge" alt="Agnóstico de Stack">
  <img src="https://img.shields.io/badge/Zero_Dependências-FF6B35?style=for-the-badge" alt="Zero Dependências">
  <img src="https://img.shields.io/badge/Linear-Integration-5E6AD2?style=for-the-badge&logo=linear&logoColor=white" alt="Integração Linear">
  <img src="https://img.shields.io/badge/Licença-MIT-blue?style=for-the-badge" alt="Licença MIT">
</p>

<p align="center">
  Português · <a href="README.md">English</a>
</p>

---

<p align="center">
  <strong>Ship — Da ideia ao Pull Request, com um único comando.</strong><br>
  Especifique, implemente, teste, audite e entregue — sem precisar coordenar nada manualmente.
</p>

<p align="center">
  <a href="#o-problema">O Problema</a> ·
  <a href="#a-solução">A Solução</a> ·
  <a href="#instalação">Instalação</a> ·
  <a href="#início-rápido">Início Rápido</a> ·
  <a href="#comandos">Comandos</a> ·
  <a href="#configuração">Configuração</a>
</p>

---

## O Problema

Você tem uma ideia. Quer implementar uma feature. Com Claude Code, o código sai rápido — mas aí começa a parte chata:

- Escrever os requisitos num lugar
- Quebrar em tarefas num outro
- Gerar os testes (e lembrar de cobrir os casos de borda)
- Verificar se tem vulnerabilidades de segurança
- Analisar se vai ficar lento em produção
- Revisar se o código segue os padrões do projeto
- Criar o Pull Request com uma descrição decente
- Atualizar o tracker de tarefas

Cada uma dessas etapas acontece numa aba diferente, num prompt diferente, e boa parte do contexto se perde pelo caminho. Se a sessão cair no meio, começa tudo de novo.

---

## A Solução

Ship é um conjunto de comandos para Claude Code que automatiza esse fluxo inteiro.

Você descreve o que quer. O Ship quebra em tarefas, implementa, testa, revisa segurança e performance, e entrega um Pull Request com tudo documentado — com agentes rodando em paralelo em cada etapa.

```bash
/ship:spec "adicionar reset de senha"   # → cria projeto, milestones e tarefas
/ship:run TASK-42                        # → implementa, testa, revisa, audita
/ship:pr                                 # → Pull Request com relatório de qualidade
```

Isso é o fluxo completo. Cada comando faz uma etapa; você só intervém quando algo merece atenção.

Por baixo do capô, a ordem das fases, os gates de qualidade e a remediação são impostos por um state machine determinístico em bash puro — não por prosa de prompt. As execuções são reproduzíveis, retomáveis após uma queda, e os gates não podem ser "convencidos" a deixar passar.

### Antes vs. Depois

| Sem Ship | Com Ship |
|---|---|
| Planejamento em chat livre | Projeto com tarefas granulares e critérios de aceite |
| "Por favor, revise isso" | Fase de verify: testes + performance + segurança + revisão de código em paralelo, um gate consolidado |
| Testes escritos na hora, sem critério | Cenários definidos no spec, gerados automaticamente nos testes |
| Verificação de segurança manual | Scan OWASP automatizado em cada entrega, com gate de bloqueio |
| "Initial commit" repetido 20 vezes | Commits atômicos e padronizados por design |
| Sessão cai e contexto se perde | Artefatos persistidos no Linear ou em arquivos locais |

---

## Instalação

Ship é um plugin do Claude Code. Instale pelo marketplace:

```bash
claude plugin marketplace add livertonoliveira/ship
claude plugin install ship
```

Pronto. Não precisa de Node.js, banco de dados ou nenhum outro binário. Ship é puramente um conjunto de comandos que instrui o Claude Code — o único requisito é ter o Claude Code instalado.

### Atualização

```bash
claude plugin update ship@ship-marketplace
```

Reinicie o Claude Code após atualizar.

> **Atenção:** `claude plugin update ship` (sem o sufixo) falha com "Plugin not found". Use sempre o nome completo `ship@ship-marketplace`.

### Auto-update

Uma vez instalado o Ship via `claude plugin marketplace add`, o cliente Claude Code **atualiza o plugin automaticamente a cada startup** — nenhum passo manual necessário. O cliente compara o `plugin.json.version` cacheado localmente com a versão publicada no marketplace e baixa conteúdo novo quando diferem.

| O quê | Comportamento |
|-------|---------------|
| Gatilho | Em todo startup do Claude Code |
| Rede | Um `git fetch` contra o repo do marketplace |
| Notificação | Silenciosa — reinicie o Claude Code para usar os comandos atualizados |
| Fonte | `livertonoliveira/ship` no GitHub |

#### Forçando uma atualização

Se não quiser esperar pelo próximo startup, rode o comando da seção [Atualização](#atualização) acima.

#### Desabilitando ou fixando versão

Para rollouts em time/empresa que precisam de controle de versão, use [`managed-settings.json`](https://code.claude.com/docs/en/settings#managed-settings):

```json
{
  "extraKnownMarketplaces": {
    "ship-marketplace": {
      "source": "livertonoliveira/ship",
      "ref": "v2.5.1"
    }
  }
}
```

Fixar `ref` em uma tag congela o plugin nessa versão. Para opt-out completo do Ship após a instalação, use `/plugin disable ship`.

Veja a [doc oficial de marketplaces de plugin do Claude Code](https://code.claude.com/docs/en/plugin-marketplaces#version-resolution-and-release-channels) para regras completas de resolução de versão.

---

## Início Rápido

```bash
# 1. Inicialize o Ship no seu projeto (faça isso uma vez por projeto)
/ship:init

# 2. Descreva a feature que quer implementar
/ship:spec "adicionar notificações por e-mail para mudanças no status do pedido"

# 3. Execute a pipeline completa para uma tarefa criada pelo spec
/ship:run MOB-42

# 4. Crie o Pull Request com commits organizados e relatório de qualidade
/ship:pr
```

O `/ship:init` detecta automaticamente o stack do projeto e configura tudo. O `/ship:spec` cria um projeto estruturado com tarefas pequenas o suficiente para caber numa única sessão. O `/ship:run` executa todas as etapas de qualidade para aquela tarefa. O `/ship:pr` empacota tudo num Pull Request limpo.

> **Atalho:** se você já tem uma tarefa no Linear — ou quer implementar algo sem passar pelo spec — pode ir direto para o `/ship:run`. O spec não é pré-requisito; ele só enriquece a pipeline com critérios de aceite e cenários de teste pré-definidos.

---

## Comandos

Ship tem dois grupos de comandos com propósitos distintos.

### Pipeline — para o dia a dia de desenvolvimento

Esses comandos fazem parte do fluxo normal de entrega. Cada um analisa apenas **o que foi alterado** na tarefa atual.

| Comando | O que faz |
|---------|-----------|
| `/ship:init` | Inicializa o Ship no projeto — detecta stack, convenções, configura o Linear, cria `ship/config.md` |
| `/ship:spec` | Decompõe uma feature em tarefas granulares, define cenários de teste por critério de aceite, cria projeto no Linear com milestones e issues |
| `/ship:run` | Executa a pipeline completa para uma tarefa: develop → verify (testes e análises de qualidade em paralelo, um gate consolidado) → homologação — sequenciada por um state machine determinístico, não por prosa de prompt |
| `/ship:plan` | Planejamento orientado a testes: decompõe a tarefa em módulos independentes e mapeia cada cenário para um slot de teste — um único `plan.md` que develop e test consomem, mantendo código e testes em sincronia |
| `/ship:develop` | Lê o plano e implementa todos os módulos sequencialmente num único contexto, em ordem de dependência (pode rodar sozinho ou dentro do `/ship:run`) |
| `/ship:test` | Gera e executa testes unitários, de integração e e2e a partir do test contract do plano. Comando standalone — dentro da pipeline, o state machine despacha os workers de teste diretamente |
| `/ship:perf` | Analisa performance do diff — detecta o tipo de projeto e adapta os agentes |
| `/ship:security` | Scan de segurança OWASP do diff com 3 agentes em paralelo por categoria de ataque |
| `/ship:review` | Revisão de código focada em SOLID, DRY, KISS, Clean Code e consistência com o projeto |
| `/ship:homolog` | Apresenta o relatório final de qualidade e aguarda aprovação |
| `/ship:pr` | Cria o Pull Request com commits atômicos e relatório de qualidade agregado |
| `/ship:graph` | Executa as tarefas independentes de uma feature em paralelo — uma workspace isolada por tarefa, arestas de dependência e de conflito de arquivos, e um merge node que verifica tudo junto |

#### Paralelismo entre tarefas — `/ship:graph`

O `/ship:run` cuida de uma tarefa por vez. Quando uma feature tem várias tarefas **independentes**, o `/ship:graph` as executa em paralelo sem mudar nada dentro de cada tarefa:

- Cada nó do grafo é um `/ship:run` completo na sua própria workspace isolada.
- Uma tarefa só é admitida quando suas arestas de dependência permitem **e** nenhuma tarefa em execução toca nos mesmos arquivos (arestas de conflito de arquivos).
- Um **merge node** serializado integra as branches finalizadas e as verifica em conjunto — ele tem no máximo 2 rodadas de correção, depois pergunta a você.
- Todos os relatórios de homologação são apresentados num único lote ao final, em vez de interromper você a cada tarefa.

```bash
/ship:graph "Minha Feature"                 # nome do projeto no Linear ou ship/changes/<dir>
/ship:graph <url-do-projeto-linear> --driver local --max-in-flight 2
```

A flag `--driver` escolhe como as workspaces são provisionadas: `manual` (padrão — o Ship diz o que abrir), `local` (git worktrees) ou `orca` (a CLI de workspaces Orca, se instalada). `--max-in-flight` limita as tarefas simultâneas (padrão 2 — cada nó é uma pipeline completa, então isso já significa muitos agentes concorrentes).

### Auditoria — para revisões periódicas do projeto

Esses comandos analisam o **projeto inteiro**, não apenas o diff atual. Use antes de releases, em revisões periódicas de saúde, ou quando quiser entender o estado geral do sistema.

| Comando | O que faz |
|---------|-----------|
| `/ship:audit:backend` | Auditoria de performance de backend em todo o projeto — candidatos varridos por script e confirmados pelo agente |
| `/ship:audit:frontend` | Auditoria de performance de frontend — roteia para Next.js (5 camadas) ou metodologia genérica (11 categorias) |
| `/ship:audit:database` | Auditoria de banco de dados — detecta e usa a metodologia de MongoDB, PostgreSQL ou MySQL |
| `/ship:audit:security` | Auditoria AppSec completa — OWASP Top 10, mapeamento CWE, nota A-F, PoC para achados críticos e altos |
| `/ship:audit:tests` | Auditoria de cobertura de testes — mapeia critérios de aceite contra testes existentes e reporta lacunas por camada |
| `/ship:audit:run` | Executa todas as auditorias aplicáveis em paralelo e consolida os resultados num único relatório |

> **Importante:** comandos de auditoria **nunca** são chamados automaticamente pelo `/ship:run`. Eles existem para ser disparados manualmente quando fizer sentido — não a cada tarefa.

---

## Configuração

Quando você roda `/ship:init`, o Ship cria um arquivo `ship/config.md` na raiz do projeto. Esse arquivo controla o comportamento de toda a pipeline.

```markdown
# Ship Config

## Project
- Name: Meu Projeto
- Type: backend          # backend | frontend | fullstack | mobile | prompt-toolkit

## Linear Integration
- Configured: yes
- Team: Engineering
- Team ID: <seu-team-id>

## Pipeline Profile
- profile: standard      # lite | standard | strict

## Pipeline Phases
- dev: enabled
- test: enabled
- perf: enabled
- security: enabled
- review: enabled
- homolog: enabled
- pr: enabled

## Gate Behavior
- on_fail: ask           # ask | fix | defer
- on_warn: ask           # ask | fix | pass

## Conventions
- Artifact language: pt-BR  # Idioma para specs, issues, docs, milestones, relatórios
- Commit style: Conventional Commits
- Atomic commits: one logical change per commit

## Test Scope
- unit: enabled
- integration: enabled
- e2e: disabled

## Scenario Depth
- depth: full            # none | light | full
```

### Perfis de Pipeline

O campo `profile` define o comportamento padrão da pipeline:

| Perfil | Descrição |
|--------|-----------|
| `lite` | Só implementação e testes — ideal para iterações rápidas |
| `standard` | Todas as fases com profundidade equilibrada — padrão recomendado |
| `strict` | Todas as fases com verificações exaustivas — gates bloqueiam até em warnings |

Você pode ajustar fases individualmente em `Pipeline Phases`. O `profile` define os defaults; as entradas individuais sobrescrevem.

### Gates de Qualidade

Em cada fase, o Ship classifica os achados por severidade e decide o que fazer:

- Achados `critical` ou `high` → gate **FAIL** → pipeline para
- Achados `medium` → gate **WARN** → pipeline pausa e pergunta ao usuário
- Achados `low` ou nenhum → gate **PASS** → pipeline continua

O campo `on_fail` controla o que acontece num FAIL: `ask` (pausa e pergunta), `fix` (agente tenta corrigir automaticamente) ou `defer` (cria uma issue de acompanhamento e continua). O campo `on_warn` faz o mesmo para WARNs: `ask`, `fix` ou `pass` (continua sem ação).

Os loops de correção automática são limitados: um gate reprovado tem no máximo 3 tentativas de correção por fase. Se os mesmos achados persistirem depois disso, o Ship para e pergunta a você em vez de ficar em loop para sempre.

### Armazenamento: Linear ou Local

Ship funciona em dois modos dependendo de você ter o Linear MCP configurado:

**Modo Linear (recomendado):** todos os artefatos — propostas, designs, tarefas, relatórios de qualidade — ficam no Linear como documentos e comentários de issues. O único arquivo local é o `ship/config.md`.

**Modo Local (alternativa):** os artefatos são escritos em `ship/changes/<feature>/` como arquivos markdown.

```
ship/
├── config.md
├── changes/
│   └── <nome-da-feature>/
│       ├── proposal.md
│       ├── design.md
│       ├── tasks.md
│       ├── report-<tarefa>.md
│       └── tracking.md
└── audits/
    ├── backend-<data>.md
    ├── frontend-<data>.md
    ├── database-<data>.md
    ├── security-<data>.md
    ├── tests-<data>.md
    └── run-<data>.md
```

### Escopo de Testes

O campo `Test Scope` controla quais camadas de teste o `/ship:test` gera durante a pipeline:

| Tipo de projeto | unit | integration | e2e |
|-----------------|------|-------------|-----|
| `prompt-toolkit` / biblioteca | enabled | disabled | disabled |
| `backend` / `fullstack` | enabled | enabled | disabled |
| `frontend` | enabled | disabled | disabled |
| `monorepo` | enabled | enabled | disabled |
| `mobile` | enabled | disabled | disabled |

Camadas desabilitadas não são geradas durante o pipeline normal. Para auditar e preencher essas lacunas, use `/ship:audit:tests`.

> O `/ship:audit:tests` audita a cobertura de testes em todas as camadas do projeto, independente de quais camadas a pipeline gera.

### Testar só o que mudou: `test:changed`

O projeto diz como testar uma mudança; o Ship garante que é isso que roda. O contrato é um script no `package.json`:

| Executor | `test:changed` |
|----------|----------------|
| Jest | `jest --changedSince=${SHIP_BASE_REF:-origin/main} --passWithNoTests` |
| Vitest | `vitest run --changed ${SHIP_BASE_REF:-origin/main} --passWithNoTests` |

Tem duas configs de Jest (unit e integration)? Encadeie as duas com `&&`, cada uma com o seu `-c`. Em stack sem `package.json`, declare o comando no `ship/config.md`: `- Test Changed: ./scripts/test-changed.sh`.

O Ship roda esse script em dois momentos: no lugar de qualquer comando de suíte inteira que um agente dispare durante uma execução, e antes de um PR entrar. **Sem ele, nada é mergeado.**

O que o script precisa fazer:

1. **Medir a partir de `SHIP_BASE_REF`.** O Ship preenche com o commit base da mudança. O trecho `:-origin/main` só vale quando você roda o script à mão; use ali a branch principal do seu projeto.
2. **Sair com erro quando um teste falha**, e com zero quando a mudança não alcança nenhum teste (`--passWithNoTests`).
3. **Terminar sozinho e manter o resumo do executor na saída.** Sem modo watch e sem silenciar a saída: sair com zero sem relatar nada conta como falha de ambiente, não como aprovação.
4. **Rodar só testes.** Build, lint e cobertura ficam em outros scripts, como o `validate`.

Jest e Vitest seguem os imports. Uma mudança que nenhum teste importa, como uma migration SQL ou um JSON lido em tempo de execução, não seleciona nada: se o seu projeto depende de arquivos assim, faça o próprio script incluir esses testes.

Para conferir, numa branch com uma mudança pequena:

```bash
SHIP_BASE_REF=$(git merge-base HEAD origin/main) pnpm test:changed
```

Devem rodar poucos arquivos, não a suíte inteira. A suíte completa continua sendo sua, para rodar quando quiser.

### Profundidade dos Cenários

O campo `Scenario Depth` controla quantos cenários de teste o `/ship:spec` cria por critério de aceite:

| Valor | Comportamento |
|-------|---------------|
| `none` | Nenhum cenário — spec contém apenas ACs e requisitos |
| `light` | Apenas o caminho feliz por AC |
| `full` | Conjunto completo: caminho feliz + casos de borda + casos de erro (padrão) |

Quando `depth` é `light` ou `full`, cada cenário recebe tags como `@SC-01`, `@AC-02`. Essas tags viajam por toda a pipeline:

- `/ship:plan` — mapeia cada `@SC-XX` para um módulo e um slot de teste numa única interpretação
- `/ship:develop` — implementa código para satisfazer cada `@SC-XX` (seguindo o plano)
- `/ship:test` — gera um teste por cenário sem precisar rederivá-los
- `/ship:audit:tests` — correlaciona cenários com testes em todo o projeto por camada e reporta o que está coberto

---

## Requisitos

| Requisito | Observação |
|-----------|------------|
| Claude Code | Obrigatório — Ship é um plugin do Claude Code |
| Linear MCP | Opcional — habilita o Modo Linear para armazenamento de artefatos |

Nenhuma outra dependência. Sem Node.js. Sem banco de dados. Sem binário para instalar ou manter.

---

## Licença

MIT

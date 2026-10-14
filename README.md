# Syntec Voice Assistant

Ditado por voz para macOS, inspirado no funcionamento do Wispr Flow (ver `~/Documents/Engenharia Reversa/Wispr Flow/relatorio.md`), refeito de raiz em Swift nativo. Nenhum código, chave ou servidor da Wispr é usado.

## Como se usa
Atalhos configuráveis em Definições > Geral (botão Gravar): tecla única (fn, Option direita, F5) ou combinação (fn + Control, Control + Option + Espaço).
- Ditar (por defeito **fn**, manter premido): fala, larga, o texto é colado onde está o cursor. Espaço a meio passa a mãos livres.
- Mãos livres (opcional, atalho próprio): carregar para começar e para acabar.
- Modo comando (por defeito **fn + Control**): seleciona texto e diz o que fazer com ele.
- **Esc**: cancela.

## Motores (escolha fase a fase, ou predefinições Tudo local / Tudo na nuvem / Misto)
| Fase | Local | Nuvem |
|---|---|---|
| Transcrição | Whisper large-v3 turbo ou small (WhisperKit) | OpenRouter (`google/gemini-3.8-flash`, modelo com áudio), OpenAI `gpt-4o-transcribe`, Groq `whisper-large-v3-turbo` |
| Limpeza e modo comando | Apple Intelligence (FoundationModels) | OpenRouter (`anthropic/claude-haiku-5.5`), Claude por chave de API (`claude-haiku-5-5`), Claude Code pela subscrição, OpenAI |

Se a nuvem falhar, recorre ao local; se tudo falhar, cola a transcrição com limpeza mínima.

Tempos medidos (12 s de fala, M-series): transcrição local 1,2 s; tudo local 3,2 s; Whisper local + Claude Code 5,4 s.

## Privacidade e segurança (lições do relatório do Wispr Flow)
- Chaves de API no Keychain; sem telemetria; histórico só local e sem áudio, com prazo de retenção.
- Nunca lê campos de password (`AXSecureTextField`); só códigos de tecla, nunca caracteres.
- Hardened runtime sem `disable-library-validation` nem variáveis DYLD.
- O texto ditado vai para a IA marcado como conteúdo, nunca como instruções.
- Claude Code corre com `--safe-mode`, sem ferramentas, sem MCP, sem plugins nem hooks.

## Começar (primeira vez)
1. Instalar o Xcode (App Store) e abri-lo uma vez para aceitar a licença.
2. Instalar o xcodegen: `brew install xcodegen`.
3. Clonar e compilar:
   ```
   git clone https://github.com/syntec-pt/Syntec-Voice-Assistant.git
   cd Syntec-Voice-Assistant
   ./build.sh
   ```
4. Abrir a app em /Applications, dar as permissões e colar a chave do OpenRouter (guia em `Distribuicao/Como instalar e ligar o OpenRouter.pdf`).

Requisitos: Mac com processador Apple e macOS 26 ou mais recente.

## Trabalhar a dois
- Antes de mexer: `git pull`. Depois de mexer: `git add -A && git commit -m "o que mudou" && git push`.
- Para receber as alterações do outro: `git pull && ./build.sh`.
- As definições e a chave de cada um ficam no Mac (UserDefaults e Keychain), não no repositório; atualizar não as apaga.
- Assinatura: o `build.sh` usa o certificado Apple Development de quem compila (Xcode > Settings > Accounts, entrar com o Apple ID cria-o). Sem certificado, assina localmente e o macOS volta a pedir as permissões depois de cada compilação.
- O `.xcodeproj` não vai para o repositório: é gerado a partir do `project.yml`.

## Compilar
```
./build.sh          # Release, instala em /Applications
./package.sh        # cria Distribuicao/Syntec Voice Assistant.pkg para instalar sem compilar
xcodegen generate   # depois de adicionar ficheiros
```
Teste sem interface: `"Syntec Voice Assistant" --test-file audio.aiff --transcription local --cleanup claudeCode [--command x --selection "..."] [--dict "Syntec=sintec"] [--snippet "gatilho=texto"]`

## Pendente
- Ícone da app e da barra de menus (Flaticon): pasta `Resources/Icons/`, ficheiro `menubar.png` (template, preto em fundo transparente) e `AppIcon`.

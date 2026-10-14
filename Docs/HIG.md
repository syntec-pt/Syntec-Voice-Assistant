# Human Interface Guidelines aplicadas ao Syntec Voice Assistant

Fonte: HIG oficiais da Apple (developer.apple.com/design/human-interface-guidelines), 37 páginas lidas a 14/10/2026.
Regra para trabalho futuro na app: antes de mexer na interface, confirmar contra esta folha.

## Regras que a app segue
- **Tipografia:** estilos de texto do sistema (macOS: Body 13, Callout 12, Subheadline 11, Footnote 10). Nada abaixo de 10 pt e nada em Light/Thin.
- **Cor:** cores semânticas do sistema nas janelas. Contraste mínimo de 4,5:1. O estado nunca é indicado só pela cor: há sempre também texto ou forma.
- **Escrita:** títulos de secção em sentence case, botões com verbo, "clicar" e nunca "tocar", erros sem "nós" e a dizer como resolver.
- **Definições:** formulário agrupado nativo, abre com Cmd+, e reabre no último pane visto. Botão de zoom inativo e sem minimizar. Atalhos para as Definições do Sistema.
- **Menu da barra:** é um menu (não um popover), com os itens mais usados no topo. Itens indisponíveis ficam desativados (não escondidos). Ordem: Definições…, Sobre, Sair.
- **Ícone da barra:** pode ser escondido nas Definições. Reabrir a app no Finder ou no Spotlight abre as Definições.
- **Barra flutuante (painel tipo HUD):**
  - pequena, não rouba o foco e só aceita o rato por cima da cápsula;
  - respeita "Reduzir movimento" (sem molas nem escalas);
  - alvos de clique de pelo menos 28 pt;
  - rótulos para o VoiceOver;
  - erros visíveis durante 6 s;
  - pode ser desligada (desvio consciente: os painéis normais escondem-se quando a app fica inativa).
- **Bloco de notas:** janela normal e não painel, porque a HIG desaconselha escrever em painéis. Guarda a posição e o tamanho, e Desfazer e Refazer funcionam pelo menu Editar.
- **Privacidade:** a frase do microfone é ativa e específica. As chaves de API ficam no Keychain e não há telemetria.
- **Atalhos:** não colidem com os do sistema (Cmd+Espaço, Ctrl+Espaço, Cmd+Q…). A app avisa quando o atalho é uma tecla usada a toda a hora.

## Desvios conscientes
- **Ícones:** Flaticon em vez de SF Symbols (regra da equipa). O da barra de menus tem de ser template (só preto e transparente) e o da app tem de passar pelo Icon Composer (camadas, 1024x1024).
- **Definições:** barra lateral em vez de toolbar de panes. A HIG diz "tipicamente toolbar", mas com 8 secções a barra lateral lê-se melhor.

## Por fazer
- Ícones (Flaticon) e ícone da app no Icon Composer, com as variantes claro, escuro e tinted.
- Ecrã de boas-vindas com pré-ecrã de permissões (um só botão "Continuar").
- Variante de alto contraste para a barra flutuante ("Increase Contrast").

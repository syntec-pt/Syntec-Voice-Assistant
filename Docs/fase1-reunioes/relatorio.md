# Fase 1 das reuniões

Data: 15/10/2026. Base recebida: a07b7d3.

## Implementação

- Captura separada do microfone e do som do Mac. Tap privado, saída sem silenciar e agregado apenas com o tap.
- Cópias PCM numa fila limitada a 64 buffers por fonte. Conversão para 16 kHz mono, cortes e escrita WAV fora das callbacks. Sobrecarga interrompe a captura com mensagem na janela.
- Blocos entre 10 e 25 segundos, preferindo pausas de 200 ms. A cauda ao pausar ou terminar pode ser menor. Uma descontinuidade do relógio abre outro bloco. Os tempos usam os timestamps de áudio, incluindo períodos sem callbacks.
- MeetingController com início manual, pausa, retoma, finalização, conclusão e interrupção. O menu abre a janela e inicia ou termina a reunião. Repouso do Mac ou mudança do microfone interrompem a captura. Sair normalmente drena as filas locais antes de autorizar a saída.
- Ditado bloqueado durante captura, pausa e finalização. O aviso aparece no overlay existente antes de qualquer acesso ao microfone ou ao controlo do volume. A repetição do último ditado também respeita este bloqueio.
- Até duas transcrições simultâneas. Cada bloco tem estado, tentativas e erro persistidos. Até três tentativas automáticas, com repetição manual apenas do bloco que falhou. Blocos concluídos não são reenviados.
- Grok STT `x-ai/grok-stt-1.0` pelo endpoint de transcrição do OpenRouter. Mantém o fornecedor configurado na app para a transcrição. Língua automática por bloco.
- Resumo pelo TextProcessor existente, Haiku `anthropic/claude-haiku-5.5`, com fornecedor exclusivo `google-vertex/europe`. O identificador do modelo coincide com o valor por omissão das definições existentes. As definições globais de limpeza não são modificadas.
- Prompt original, versionado em MeetingPrompts.swift. Notas humanas e segmentos serializados em JSON como dados sem autoridade. Prioridades das notas, temas, números, próximos passos, questões em aberto e referências a segmentos. Língua da reunião, com PT-PT em português.
- Janela SwiftUI com Theme, notas editáveis, transcrição ordenada por início, estado de cada fonte, repetição de falhas e resumo Markdown. Lista de reuniões anteriores para reabrir. Novas versões do resumo são acrescentadas sem substituir as notas humanas.
- SwiftData numa loja independente `reunioes.store`, com quatro modelos novos. A loja `dados.store` e os seus modelos permanecem intactos. Recuperação de sessões incompletas como interrompidas, com blocos em processamento devolvidos à fila quando a pessoa retoma a finalização.
- WAV em `Audios`, abrangido pelo AudioArchive.prune e por `audioRetentionHours`, 24 horas por omissão. A captura de reuniões precisa destes ficheiros mesmo com a opção de arquivo dos ditados desligada. A limpeza existente corre no arranque e de hora a hora.
- DiagLog com início, fim da captura, blocos por fonte, tentativas, falhas, tempo e custo reportado do resumo. O custo depende de `usage.cost` devolvido pelo fornecedor. Não regista o conteúdo das notas nem da fala.

## Ficheiros

| Caminho | Responsabilidade |
|---|---|
| Sources/Meetings/MeetingCore.swift | Estados, fontes, chunker e ordenação |
| Sources/Meetings/MeetingAudio.swift | Microfone, process tap, conversão e ficheiros |
| Sources/Meetings/MeetingModels.swift | Reuniões, segmentos e duas classes de notas |
| Sources/Meetings/MeetingStore.swift | Loja independente e recuperação |
| Sources/Meetings/MeetingController.swift | Ciclo, fila, repetição e resumo |
| Sources/Meetings/MeetingPrompts.swift | Prompt e versão |
| Sources/UI/MeetingsWindow.swift | Janela e lista de reuniões |
| Sources/Debug/MeetingTests.swift | Cortes, fronteiras, ordenação e prompt |
| Sources/Debug/MeetingAudioTests.swift | Ficheiros reais, drenagem e lacuna temporal |
| Sources/Debug/MeetingStoreTests.swift | Persistência, recuperação e versões, para CI |
| Sources/App/main.swift | Entrada --test-meeting |
| Sources/App/AppDelegate.swift | Menu, recuperação e fim ao sair |
| Sources/Core/DictationController.swift | Exclusão do ditado e aviso no overlay |
| Sources/Transcription/CloudTranscription.swift | Modelo e fornecedor explícitos por instância |
| Sources/Processing/TextProcessor.swift | Fornecedor explícito e opção sem fallback |
| project.yml e Resources/Info.plist | Descrição de captura em PT-PT |
| .github/workflows/compilar.yml | Execução de --test-meeting |
| Scripts/test-meeting-local.sh | Testes de núcleo e ficheiros sem SwiftData |

O project.yml inclui recursivamente `Sources` em `targets.SyntecVoiceAssistant.sources`. Todos os Swift novos estão nessa pasta. O alvo existente continua em macOS 26.0; não foi alterado para 14.2.

## APIs conferidas

Assinaturas C lidas nos headers do SDK local MacOSX14.5. Os nomes Swift da captura passaram por `swiftc -typecheck` contra o SDK das Command Line Tools.

```swift
CATapDescription(stereoGlobalTapButExcludeProcesses: [AudioObjectID])
AVAudioEngine.inputNode.installTap(onBus:bufferSize:format:block:)
AVAudioEngine.start() throws
AVAudioEngine.stop()
AVAudioConverter(from: AVAudioFormat, to: AVAudioFormat)
AVAudioConverter.convert(to:error:withInputFrom:)
AVAudioTime.seconds(forHostTime: UInt64) -> TimeInterval
```

```c
// macOS 14.2+
OSStatus AudioHardwareCreateProcessTap(CATapDescription *inDescription, AudioObjectID *outTapID);
OSStatus AudioHardwareDestroyProcessTap(AudioObjectID inTapID);
// Agregado privado, incluindo kAudioAggregateDeviceTapListKey e kAudioSubTapUIDKey.
OSStatus AudioHardwareCreateAggregateDevice(CFDictionaryRef inDescription, AudioObjectID *outDeviceID);
OSStatus AudioHardwareDestroyAggregateDevice(AudioObjectID inDeviceID);
OSStatus AudioDeviceCreateIOProcIDWithBlock(AudioDeviceIOProcID *outIOProcID,
    AudioObjectID inDevice, dispatch_queue_t inDispatchQueue, AudioDeviceIOBlock inIOBlock);
OSStatus AudioDeviceStart(AudioObjectID inDevice, AudioDeviceIOProcID inProcID);
OSStatus AudioDeviceStop(AudioObjectID inDevice, AudioDeviceIOProcID inProcID);
OSStatus AudioDeviceDestroyIOProcID(AudioObjectID inDevice, AudioDeviceIOProcID inIOProcID);
OSStatus AudioObjectGetPropertyData(AudioObjectID inObjectID,
    const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize,
    const void *inQualifierData, UInt32 *ioDataSize, void *outData);
```

O formato vem de `kAudioTapPropertyFormat`. `muteBehavior = .unmuted` mantém a reprodução normal. `NSAudioCaptureUsageDescription` consta das duas fontes de configuração do Info.plist.

Referência primária: [CATapDescription, Apple](https://developer.apple.com/documentation/coreaudio/catapdescription). A verificação de tipos local confirma as chamadas efetivamente usadas, sem instalar Xcode.

## Provas e limites

- `Scripts/test-meeting-local.sh`: compila e executa os testes do chunker, da linha de tempo, do prompt e da escrita WAV. Inclui controlos negativos. O protocolo de transcrição recebe apenas uma declaração mínima de DictationLanguage no harness; SwiftData, UI, rede e o controlador não fazem parte deste teste local.
- Captura verificada com `swiftc -typecheck`, usando o AudioRecorder real e o tipo de erro existente. O controlador também recebeu uma verificação de tipos com dependências substituídas, que só prova a sua consistência Swift local.
- Todos os Swift alterados passam pela análise sintática do compilador. Info.plist passa `plutil -lint`. `git diff --check` sem erros. Pesquisa de novas chamadas de avisos nativos vazia.
- O workflow executa --test-meeting depois da build completa. Esse comando inclui o teste SwiftData em memória e os testes de áudio, sem pedir acesso ao microfone nem contactar fornecedores.
- Não foi executada uma build completa, não foi instalado Xcode e não foi corrido swift build. SwiftData, Query e a integração SwiftUI aguardam o GitHub Actions. Os testes SwiftData não foram executados neste Mac.
- Não houve teste físico de microfone, captura do sistema, permissões, mudança de dispositivo, suspensão ou chamadas ao OpenRouter. É necessário instalar uma app assinada e verificar as duas fontes, os volumes e uma reunião em PT-PT mais outra em inglês.
- Uma morte abrupta pode perder a cauda ainda em memória, até 25 segundos por fonte. Uma morte entre escrever o WAV e persistir o segmento pode deixar um ficheiro órfão, apagado pela retenção. A saída normal tenta guardar a cauda.
- Separação por fonte não distingue pessoas dentro do som do Mac. Sem auscultadores, o microfone pode captar eco dos altifalantes. Não há cancelamento de eco nesta fase.
- Não há deteção automática de fim ou troca do dispositivo de saída do Mac. Reuniões muito longas podem ultrapassar a janela de contexto ou o limite de saída do resumo. Esses casos devem resultar em erro visível, sem perder notas humanas ou transcrição.
- Os IDs das referências são estáveis por reunião. O modelo é instruído a citar os segmentos, mas não existe validação semântica automática das afirmações geradas.
- A revisão independente Sonnet foi tentada uma vez com ferramentas desativadas. O CLI devolveu `Not logged in`; não existe aprovação independente.

## Pendências da entrega neste ambiente

O pedido indicava `~/dev/Syntec-Voice-Assistant`. O transporte forneceu um checkout isolado em `~/remoto/codex-plugin-projects/95b5bc02-a9be-4e2d-8c17-ff2ed684f1c0`, em a07b7d3, ramo `main`, sem remote. A escrita de .git/index.lock foi recusada pelo sandbox. Os commits são criados numa cópia temporária em `/tmp/sva-meeting-delivery` e entregues num bundle Git em `Docs/fase1-reunioes/commits.bundle`, para o processo de recolha importar sobre a07b7d3. O checkout recebido conserva os ficheiros alterados. Não foi feito push.

O caminho `~/dev/terceiros/engenharia-inversa/fusao.md` não existe neste ambiente. Foi pedida a disponibilização das seis secções. O contrato desta mensagem foi a fonte disponível para a implementação; a conformidade com aquele documento permanece por conferir.

A pasta externa pedida para o relatório também não existe neste Mac e fica fora das raízes de escrita autorizadas. Esta cópia acompanha os commits em `Docs/fase1-reunioes/relatorio.md`. O processo que recolhe a entrega deve copiá-la para `~/dev/terceiros/fase1-reunioes/relatorio.md` no computador de destino.

## Fase 2

Nenhuma destas pendências de build, teste físico ou leitura do desenho é classificada como fase 2. Continuam a ser validação da fase 1.

Ficam fora desta implementação a deteção automática de reuniões, calendário, diarização de pessoas, ditado simultâneo, recuperação da cauda após crash e resumo hierárquico para reuniões extensas. O âmbito exato da fase 2 exige consultar o Plano por fases do fusao.md original.

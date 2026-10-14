#!/bin/bash
set -euo pipefail
# Cria Distribuicao/Syntec Voice Assistant.pkg: duplo clique instala em /Applications e abre a app.
# Leva as predefinições do Nico (estão no código, Settings.swift) e nenhuma chave de API (essas vivem no Keychain).
cd "$(dirname "$0")"
xcodegen generate >/dev/null
# Assinatura: usa o certificado Apple Development de quem compila (cada um tem o seu).
# Sem certificado, assina localmente (ad hoc); funciona, mas o macOS volta a pedir as permissões a cada compilação.
TEAM=$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p' | head -1)
if [ -n "$TEAM" ]; then SIGN=(CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$TEAM")
else SIGN=(CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM=""); echo "Sem certificado Apple Development: assinatura local (ad hoc)."; fi
xcodebuild -project SyntecVoiceAssistant.xcodeproj -scheme SyntecVoiceAssistant -configuration Release \
  -derivedDataPath .build/DerivedData "${SIGN[@]}" build | grep -E 'error:|BUILD (SUCCEEDED|FAILED)'
APP=".build/DerivedData/Build/Products/Release/Syntec Voice Assistant.app"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
WORK=.build/pkg
rm -rf "$WORK" && mkdir -p "$WORK/root"
cp -R "$APP" "$WORK/root/"
# Garantia: nenhuma chave de API dentro da app.
if grep -rIlqE 'sk-or-v1-[A-Za-z0-9]{20,}|sk-ant-[A-Za-z0-9_-]{20,}|gsk_[A-Za-z0-9]{20,}' "$WORK/root"; then
  echo "ERRO: encontrei algo parecido com uma chave de API dentro da app." >&2; exit 1
fi
pkgbuild --analyze --root "$WORK/root" "$WORK/component.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$WORK/component.plist"
pkgbuild --root "$WORK/root" --component-plist "$WORK/component.plist" --install-location /Applications \
  --scripts Distribuicao/scripts --identifier agency.syntec.VoiceAssistant.pkg --version "$VERSION" "$WORK/app.pkg" >/dev/null
cat > "$WORK/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Syntec Voice Assistant</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
    <domains enable_localSystem="true"/>
    <allowed-os-versions><os-version min="26.0"/></allowed-os-versions>
    <choices-outline><line choice="app"/></choices-outline>
    <choice id="app" visible="false"><pkg-ref id="agency.syntec.VoiceAssistant.pkg"/></choice>
    <pkg-ref id="agency.syntec.VoiceAssistant.pkg" version="$VERSION" onConclusion="none">app.pkg</pkg-ref>
</installer-gui-script>
XML
mkdir -p Distribuicao
productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" "Distribuicao/Syntec Voice Assistant.pkg" >/dev/null
echo "Pacote: Distribuicao/Syntec Voice Assistant.pkg (versão $VERSION, $(du -h "Distribuicao/Syntec Voice Assistant.pkg" | cut -f1))"

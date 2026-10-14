#!/bin/bash
set -euo pipefail
# Compila em Release e instala em /Applications.
# A app é assinada com o certificado Apple Development, por isso as permissões
# (microfone, acessibilidade) mantêm-se entre compilações.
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
pkill -x "Syntec Voice Assistant" 2>/dev/null || true
rm -rf "/Applications/Syntec Voice Assistant.app"
cp -R "$APP" /Applications/
echo "Instalada em /Applications/Syntec Voice Assistant.app"

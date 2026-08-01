#!/bin/bash

DESTINO="/sdcard/Download"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

if [ ! -d "build/libs" ]; then
    echo "Erro: Pasta build/libs não encontrada. Execute ./gradlew build primeiro!"
    exit 1
fi

echo "--- Copiando arquivos .jar para $DESTINO ---"

for jar in build/libs/*.jar; do
    if [ -f "$jar" ]; then
        NOME_BASE=$(basename "$jar" .jar)
        NOVO_NOME="${NOME_BASE}_${TIMESTAMP}.jar"
        cp "$jar" "$DESTINO/$NOVO_NOME"
        echo "✓ Enviado: $NOVO_NOME"
    fi
done

echo "Concluído!"

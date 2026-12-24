#!/usr/bin/env bash
# Entrada permanente do Netlivres. Fixar este arquivo por commit na Cloudflare.
set -euo pipefail

netlivres_distribuicao() (
    umask 077
    local operacao='install'
    local origem='https://raw.githubusercontent.com/leostrongGG/netlivres-installer/main'
    local tmp hash consulta
    tmp=$(mktemp -d /tmp/netlivres-release.XXXXXXXX)
    trap 'rm -rf -- "$tmp"' EXIT
    cd "$tmp"
    cat > chave.pem <<'NETLIVRES_CHAVE'
-----BEGIN PUBLIC KEY-----
MCowBQYDK2VwAyEAd4jx+pF4kDyetNEWW5UpOOy3NLhXPsKeDKi7KifZlhQ=
-----END PUBLIC KEY-----
NETLIVRES_CHAVE

    baixar() {
        curl -qfsS --proto '=https' --connect-timeout 10 --max-time 45 --retry 2 \
            --max-filesize 1048576 -o "$2" "$origem/$1$consulta"
    }

    # A assinatura cobre a versão, o digest da imagem e os hashes dos dois scripts.
    # Se o cache servir arquivos de commits diferentes, tentar novamente sem misturá-los.
    for consulta in '' "?consulta=$(date +%s)-$$"; do
        baixar release.json release.json || continue
        baixar release.json.sig release.json.sig || continue
        openssl pkeyutl -verify -pubin -inkey chave.pem -rawin -in release.json \
            -sigfile release.json.sig >/dev/null || continue
        grep -qx '  "formato": 1,' release.json || continue
        hash=$(sed -nE 's/^  "'"$operacao"'_sha256": "([0-9a-f]{64})",?$/\1/p' release.json)
        [[ "$hash" =~ ^[a-f0-9]{64}$ ]] || continue
        baixar "scripts/$operacao.sh" tarefa.sh || continue
        printf '%s  tarefa.sh\n' "$hash" | sha256sum --status -c - || continue
        if [[ $# == 1 && $1 == --versao ]]; then
            echo "Netlivres — manifesto e $operacao.sh verificados"
            cat release.json
            exit 0
        fi
        # Não herdar o stdin do curl. A tarefa abre /dev/tty apenas para operações interativas.
        bash ./tarefa.sh "$@" </dev/null
        exit $?
    done
    echo 'Não foi possível validar a distribuição do Netlivres. Nada executado. Verifique rede, OpenSSL 3 e publicação.' >&2
    exit 1
)

netlivres_distribuicao "$@"

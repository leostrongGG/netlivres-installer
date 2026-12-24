# Histórico da distribuição

## v0.1.0-rc.3

- Entradas permanentes para instalar e atualizar manualmente, com verificação da assinatura Ed25519 e dos hashes dos scripts.
- Novo modo `--versao` para consultar a publicação sem Docker, sem autenticação e sem executar o instalador ou o atualizador.
- A imagem Netlivres permanece em 0.1.0-rc.1. A publicação não agenda tarefas nas VPS.

## v0.1.0-rc.2

- Senha inicial no terminal, novas tentativas de HTTPS e opção de finalizar o primeiro acesso.
- Atualizador manual com backup local, validação de compatibilidade e tentativa de retorno à imagem anterior.

## v0.1.0-rc.1

- Instalação inicial na VPS Ubuntu 24.04 com Docker, Compose, Caddy e MariaDB.

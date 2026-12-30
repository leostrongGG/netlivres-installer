# Histórico da distribuição

## Imagem 0.1.0-rc.6 e atualização manual

- Classificação `+18` por categoria de produtos no painel, administração e API v1, ocultando automaticamente produtos de categorias restritas na Vitrine, Vendas Online e recomendações de Minha Conta para visitantes e clientes sem `+18` habilitado.
- Proteção de decimais com vírgula e validação de colunas na exportação e importação em massa de produtos via CSV.
- Migração homologada de categorias `+18` com backup local prévio e proteção de dados na reversão.

## Imagem 0.1.0-rc.5 e atualização manual

- Reconhecimento automático de login do cliente ao acessar lojas com domínio próprio ativo, mantendo sessão sincronizada entre subdomínios e domínios externos.
- Ocultação dos registros DNS antes do cadastro de domínio, correções de compartilhamento, WhatsApp, e-mail e Google Maps na barra lateral das lojas, e alinhamento dos botões de ação de usuários.
- Remoção do campo legado de vídeo nos banners com migração homologada no atualizador.

## Imagem 0.1.0-rc.4 e atualização manual

- Autenticação entre domínios (`minhaconta` e estabelecimentos com domínio próprio ativo), mantendo login, sessão persistente de 30 dias, retorno à loja e logout sincronizados.
- Unificação de sessão e validação entre `www` e domínio raiz, retorno direto ao checkout após cadastro de endereço ou edição de perfil e ajustes nas rotas de sacola e pedidos.

## Imagem 0.1.0-rc.3 e atualização manual

- Capas separadas para celular e computador, busca flutuante no celular, rodapé revisado para privacidade e seção de texto em Markdown no layout das lojas.
- Unificação da modalidade de taxa fixa de entrega, reabertura de sugestões de bairros, normalização de cores hexadecimais e ordenação livre da seção de banners.
- Migração verificada de capa desktop com backup local prévio e proteção de dados no retorno.

## Armazenamento opcional da credencial GHCR

- `--salvar-ghcr` valida o acesso ao pacote e guarda o token de leitura com a chave do host. `--remover-ghcr` apaga a cópia local.
- O atualizador reutiliza a credencial para baixar imagens. A confirmação manual e a versão 0.1.0-rc.2 permanecem.

## Imagem 0.1.0-rc.2 e atualização manual

- Correções nos painéis, na navegação, no PDV, nos cadastros de lojas, nos pagamentos e na edição de layout.
- Horários 24h com migração verificada, backup antes da troca e retorno condicionado à preservação dos dados.
- Correção da verificação das imagens de infraestrutura em instalações novas. Os comandos e as entradas permanentes continuam os mesmos.

## v0.1.0-rc.3

- Entradas permanentes para instalar e atualizar manualmente, com verificação da assinatura Ed25519 e dos hashes dos scripts.
- Novo modo `--versao` para consultar a publicação sem Docker, sem autenticação e sem executar o instalador ou o atualizador.
- A imagem Netlivres permanece em 0.1.0-rc.1. A publicação não agenda tarefas nas VPS.

## v0.1.0-rc.2

- Senha inicial no terminal, novas tentativas de HTTPS e opção de finalizar o primeiro acesso.
- Atualizador manual com backup local, validação de compatibilidade e tentativa de retorno à imagem anterior.

## v0.1.0-rc.1

- Instalação inicial na VPS Ubuntu 24.04 com Docker, Compose, Caddy e MariaDB.

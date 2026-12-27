# Instalador Netlivres

Este instalador configura a aplicação numa VPS dedicada de homologação. A imagem está no GHCR privado. O instalador público não contém a aplicação nem credenciais.

## Distribuição manual

O operador de cada SaaS decide quando consultar e quando atualizar. Publicar uma versão ou acessar o site não dispara uma atualização. Não há serviço, cron, timer nem backup periódico instalado por estes scripts.

Os arquivos de entrada `install.sh` e `update.sh` têm uma chave pública fixa. Quando invocados, baixam de `main` o manifesto `release.json`, a assinatura `release.json.sig` e o programa correspondente em `scripts/`. Antes de executar, verificam a assinatura e o SHA-256. Um erro de validação interrompe a execução. O manifesto identifica a imagem pelo digest exato e inclui o hash do inventário. Não execute arquivos de `scripts/` diretamente.

Para conferir a publicação assinada sem instalar e sem acesso administrativo, use

```bash
curl -fsSL https://raw.githubusercontent.com/leostrongGG/netlivres-installer/v0.1.0-rc.3/update.sh | bash -s -- --versao
```

Os endereços curtos são `https://get.netlivres.com/` e `https://update.netlivres.com/`. O operador da distribuição precisa apontá-los ao commit fixo que contém a chave pública esperada. Use os links diretos se os endereços curtos ainda estiverem na versão anterior. Confira o [histórico](CHANGELOG.md).

## Preparar a VPS

- Ubuntu Server 24.04 LTS amd64 limpo, com systemd, APT e acesso de administrador. Use uma VPS dedicada. Não rode em um servidor de produção ou com outra instalação do Docker.
- Portas TCP 80 e 443 livres e acessíveis pela internet. A instalação publica o site com HTTPS pelo Caddy.
- Registros DNS A para o domínio e o curinga de lojas, apontando diretamente para o mesmo IPv4 da VPS. Por exemplo, use `piloto.exemplo.com` e `*.piloto.exemplo.com`, sem proxy ou AAAA.
- Acesso de leitura ao pacote privado do GHCR. Use um token clássico com validade definida e `read:packages` da conta autorizada. Nunca coloque o token no comando.

## Instalar

Entre na VPS por SSH interativo. O comando precisa de Bash, curl, certificados, OpenSSL 3 e sudo (como root, omita sudo). Se faltar uma dependência para buscar ou validar a distribuição, execute primeiro `sudo apt-get update && sudo apt-get install -y ca-certificates curl openssl`.

O instalador confere o domínio e o curinga no DNS, a disponibilidade das portas, o Ubuntu e a presença de uma instalação anterior. Se faltar Python 3, solicita autorização para instalar esse pré-requisito. Depois da confirmação `INSTALAR`, executa `apt-get update`, simula a instalação das dependências, executa `apt-get upgrade` com pacotes novos permitidos e sem remoções, e instala Docker Engine, Compose v2, Buildx, curl, certificados e Python 3 pelos repositórios do Ubuntu. O serviço Docker inicia automaticamente e fica habilitado no boot. O upgrade pode reiniciar serviços. Se o Ubuntu pedir uma reinicialização da VPS, planeje-a após instalar.

Substitua o domínio e o e-mail do administrador. Para verificar os pré-requisitos sem iniciar a instalação, acrescente `--verificar` antes do domínio.

```bash
curl -fsSL https://raw.githubusercontent.com/leostrongGG/netlivres-installer/v0.1.0-rc.3/install.sh | sudo bash -s -- piloto.exemplo.com admin@exemplo.com
```

O script tem privilégios administrativos. Para revisar o conteúdo antes de executar, baixe `install.sh`, confira o SHA-256 por um canal confiável e execute `sudo bash install.sh piloto.exemplo.com admin@exemplo.com`.

Confirme o IPv4 e os dados antes de digitar `INSTALAR`. O instalador pede o token sem exibi-lo no terminal se a imagem ainda precisar ser baixada. A autorização é temporária. O site ficará acessível pela internet mesmo com a imagem privada.

## Acesso

Entre em `https://piloto.exemplo.com/login/` com o e-mail informado. No final, o instalador exibe a senha inicial diretamente no terminal da sessão SSH. Não compartilhe a tela ou uma gravação desse terminal. Troque a senha e remova o arquivo de uso inicial `/opt/netlivres/segredos/admin` depois de validar o novo login. Guarde backups das configurações e dos volumes, com a chave da aplicação protegida separadamente do banco.

A execução recusa instalações existentes. Para verificar o estado, use `sudo docker compose -f /opt/netlivres/compose.yaml ps -a`. O serviço init deve terminar com sucesso. Para reiniciar após uma parada, use `sudo docker compose -f /opt/netlivres/compose.yaml up -d --pull never`. Preserve os volumes em caso de falha.

## Concluir a verificação após um timeout

Se o banco foi preparado e os serviços estão ativos, não reinstale. O script tenta HTTPS até quatro vezes por rota. Código de saída 2 após o aviso de HTTPS pendente indica que os serviços subiram e falta verificar a conexão. Confira os logs do Caddy com `sudo docker compose -f /opt/netlivres/compose.yaml logs --tail=60 web`. Use o comando a seguir em sessão privada para repetir as verificações e mostrar a senha inicial se ela ainda corresponder ao administrador. O comando atende também a instalações da primeira versão.

```bash
curl -fsSL https://raw.githubusercontent.com/leostrongGG/netlivres-installer/v0.1.0-rc.3/update.sh | sudo bash -s -- --finalizar
```

## Atualizar uma instalação

A versão da entrada é independente da versão da imagem. A entrada v0.1.0-rc.3 consulta a versão publicada no manifesto assinado a cada execução manual. A opção `--verificar` compara a versão instalada e verifica o HTTPS, sem baixar a imagem ou interromper o serviço.

```bash
# Diagnóstico sem exibir a senha nem trocar imagens
curl -fsSL https://raw.githubusercontent.com/leostrongGG/netlivres-installer/v0.1.0-rc.3/update.sh | sudo bash -s -- --verificar
```

Para solicitar a atualização manual, execute

```bash
curl -fsSL https://raw.githubusercontent.com/leostrongGG/netlivres-installer/v0.1.0-rc.3/update.sh | sudo bash
```

### Guardar o acesso ao GHCR nesta VPS

Após a instalação, execute uma vez em terminal privado como root. Use um token clássico com `read:packages` da conta autorizada. O comando verifica o pacote remoto e guarda a credencial para os próximos downloads. Repita o comando para substituir o token quando expirar ou for revogado.

```bash
curl -fsSL https://update.netlivres.com | sudo bash -s -- --salvar-ghcr
```

O Ubuntu 24.04 usa `systemd-creds` com a chave do host. O arquivo `/etc/netlivres/ghcr.cred` pertence ao root e tem permissão 0600. A configuração temporária do Docker fica em `/dev/shm` durante a consulta ou o download. O root da VPS pode recuperar o token. Proteja também a chave do host e os snapshots. Para uma VPS nova, cadastre outra credencial. O token fica fora dos volumes e do backup da aplicação.

Para apagar o arquivo local, execute o comando abaixo. Para invalidar a credencial no GitHub, revogue o token na conta.

```bash
curl -fsSL https://update.netlivres.com | sudo bash -s -- --remover-ghcr
```

### Atualizar a aplicação

Se a versão instalada for igual ou mais recente, o script preserva os serviços e confere o HTTPS. Em uma atualização, confirme com `ATUALIZAR` e forneça o token de leitura somente no terminal quando solicitado. O atualizador reutiliza a credencial salva e só consulta o GHCR se precisar baixar a imagem.

A atualização para a imagem 0.1.0-rc.2 permite somente bancos com arquivos idênticos ou a inclusão da migração revisada de horários 24h. O atualizador confere o inventário e o SHA-256 do arquivo. Qualquer outra diferença nos arquivos do banco interrompe a operação antes de parar os serviços. A migração preserva os horários existentes. A atualização mantém configurações, chaves, credenciais, volumes, MariaDB e Caddy, sem executar APT nem reaplicar os dados iniciais.

Planeje indisponibilidade e mantenha backup externo completo. O script para os serviços da aplicação, grava uma cópia local do banco, dos dados da aplicação e das configurações em `/opt/netlivres/backups`, troca a imagem e verifica a saúde. As chaves, certificados e volumes de infraestrutura dependem do seu backup externo.

Se a ativação falhar, o script tenta reverter a migração e retomar a versão anterior. Se alguma loja já estiver em modo 24h, a reversão é interrompida para evitar perda de dados. Nesse caso, mantenha a aplicação em manutenção e confira o backup antes de intervir. Não restaura automaticamente o SQL nem apaga volumes. Em caso de interrupção com o marcador `/opt/netlivres/atualizacao-pendente`, preserve os arquivos e verifique o estado da instalação e do backup antes de continuar.

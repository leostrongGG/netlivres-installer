# Instalador Netlivres

Este instalador configura a aplicação numa VPS dedicada de homologação. A imagem está no GHCR privado. O instalador público não contém a aplicação nem credenciais.

## Preparar a VPS

- Ubuntu Server 24.04 LTS amd64 limpo, com systemd, APT e acesso de administrador. Use uma VPS dedicada. Não rode em um servidor de produção ou com outra instalação do Docker.
- Portas TCP 80 e 443 livres e acessíveis pela internet. A instalação publica o site com HTTPS pelo Caddy.
- Registros DNS A para o domínio e o curinga de lojas, apontando diretamente para o mesmo IPv4 da VPS. Por exemplo, use `piloto.exemplo.com` e `*.piloto.exemplo.com`, sem proxy ou AAAA.
- Acesso de leitura ao pacote privado do GHCR. Use um token clássico de curta duração com `read:packages` da conta autorizada. Nunca coloque o token no comando.

## Instalar

Entre na VPS por SSH interativo. O comando precisa de Bash, curl, certificados e sudo (como root, omita sudo). Se faltar curl ou a cadeia de certificados, execute primeiro `sudo apt-get update && sudo apt-get install -y ca-certificates curl`.

O instalador confere o domínio e o curinga no DNS, a disponibilidade das portas, o Ubuntu e a presença de uma instalação anterior. Se faltar Python 3, solicita autorização para instalar esse pré-requisito. Depois da confirmação `INSTALAR`, executa `apt-get update`, simula a instalação das dependências, executa `apt-get upgrade` com pacotes novos permitidos e sem remoções, e instala Docker Engine, Compose v2, Buildx, curl, certificados e Python 3 pelos repositórios do Ubuntu. O serviço Docker inicia automaticamente e fica habilitado no boot. O upgrade pode reiniciar serviços. Se o Ubuntu pedir uma reinicialização da VPS, planeje-a após instalar.

Substitua o domínio e o e-mail do administrador. Para verificar os pré-requisitos sem iniciar a instalação, acrescente `--verificar` antes do domínio.

```bash
curl -fsSL https://raw.githubusercontent.com/leostrongGG/netlivres-installer/v0.1.0-rc.1/install.sh | sudo bash -s -- piloto.exemplo.com admin@exemplo.com
```

O script tem privilégios administrativos. Para revisar o conteúdo antes de executar, baixe `install.sh`, confira o SHA-256 por um canal confiável e execute `sudo bash install.sh piloto.exemplo.com admin@exemplo.com`.

Confirme o IPv4 e os dados antes de digitar `INSTALAR`. O instalador pede o token sem exibi-lo no terminal se a imagem ainda precisar ser baixada. A autorização é temporária. O site ficará acessível pela internet mesmo com a imagem privada.

## Acesso

Entre em `https://piloto.exemplo.com/login/` com o e-mail informado. Consulte a senha inicial em terminal privado com `sudo cat /opt/netlivres/segredos/admin`. Troque a senha e remova esse arquivo após confirmar o novo login. Guarde backups das configurações e dos volumes, com a chave da aplicação protegida separadamente do banco.

A execução recusa instalações existentes. Para verificar o estado, use `sudo docker compose -f /opt/netlivres/compose.yaml ps -a`. O serviço init deve terminar com sucesso. Para reiniciar após uma parada, use `sudo docker compose -f /opt/netlivres/compose.yaml up -d --pull never`. Preserve os volumes em caso de falha.

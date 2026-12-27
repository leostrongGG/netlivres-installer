#!/usr/bin/env bash
# Instalador Netlivres. Uso: bash install.sh dominio email
# O token do GHCR é lido no terminal, nunca na linha de comando.
set -euo pipefail
umask 077

netlivres_install() (
    case "$#" in
        1) [[ "$1" == --help || "$1" == -h ]] || { echo 'Informe domínio e e-mail.' >&2; exit 2; } ;;
        2) [[ "$1" != -* && "$2" != -* ]] || { echo 'Argumentos inválidos.' >&2; exit 2; } ;;
        3) [[ "$1" == --verificar && "$2" != -* && "$3" != -* ]] || exit 2 ;;
        *) echo 'Uso: bash install.sh [--verificar] DOMINIO EMAIL' >&2; exit 2 ;;
    esac
    if [[ "$1" == --help || "$1" == -h ]]; then
        echo 'Uso: bash install.sh [--verificar] DOMINIO EMAIL'
        echo 'Ubuntu 24.04 amd64. Use --verificar para conferir os requisitos sem instalar.'
        exit 0
    fi
    work=$(mktemp -d /tmp/netlivres-install.XXXXXXXX)
    trap 'rm -rf -- "$work"' EXIT
    cp -- release.json "$work/release.json"
    cd "$work"
    cat > 'comum.py' <<'NETLIVRES_acbf8f6f25134acd'
"""Operações comuns aos scripts de instalação e atualização."""
import base64
import getpass
import hashlib
import json
import os
from pathlib import Path
import re
import time
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
RELEASE = json.loads((HERE / 'release.json').read_text())
IMAGE = RELEASE['imagem']
GHCR_FILE = Path('/etc/netlivres/ghcr.cred')
GHCR_NAME = 'netlivres-ghcr'


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def output(*cmd):
    return subprocess.check_output(cmd, text=True).strip()


def run(*cmd, **kwargs):
    subprocess.run(cmd, check=True, **kwargs)


def installed(image):
    return subprocess.run(['docker', 'image', 'inspect', image],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def ghcr_command(token, *command):
    # A configuração Docker só existe em memória durante a operação.
    require(re.fullmatch(r'[a-zA-Z0-9_]+', token), 'Token GHCR inválido.')
    require(os.path.ismount('/dev/shm'), 'O armazenamento temporário /dev/shm está indisponível.')
    with tempfile.TemporaryDirectory(dir='/dev/shm', prefix='netlivre-ghcr-') as config:
        auth = base64.b64encode(('leostrongGG:' + token).encode()).decode()
        (Path(config) / 'config.json').write_text(json.dumps({'auths': {'ghcr.io': {'auth': auth}}}))
        run('docker', '--config', config, *command)


def ask_ghcr():
    require(sys.stdin.isatty(), 'Abra uma sessão interativa para autenticar no GHCR.')
    return getpass.getpass('Token clássico GitHub de leostrongGG com read:packages: ')


def save_ghcr():
    token = ask_ghcr()
    # Conferir o pacote remoto mesmo se a imagem já estiver no cache do Docker.
    try:
        ghcr_command(token, 'buildx', 'imagetools', 'inspect', IMAGE)
    except subprocess.CalledProcessError:
        sys.exit('Falha ao verificar o pacote no GHCR. Confira o token e a conexão antes de tentar novamente.')
    directory = GHCR_FILE.parent
    directory.mkdir(mode=0o700, exist_ok=True)
    require(not directory.is_symlink() and directory.stat().st_uid == os.geteuid()
            and not directory.stat().st_mode & 0o077, 'Confira as permissões de /etc/netlivres.')
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        encrypted = Path(tmp) / GHCR_FILE.name
        run('systemd-creds', 'encrypt', '--with-key=host', '--name=' + GHCR_NAME,
            '-', encrypted, input=token.encode())
        encrypted.chmod(0o600)
        os.replace(encrypted, GHCR_FILE)
    print('Credencial GHCR salva para os próximos downloads nesta VPS.')


def read_ghcr():
    if not GHCR_FILE.exists():
        return ask_ghcr()
    require(not GHCR_FILE.is_symlink() and GHCR_FILE.is_file() and GHCR_FILE.stat().st_uid == os.geteuid()
            and not GHCR_FILE.stat().st_mode & 0o077, 'Confira as permissões da credencial GHCR.')
    return output('systemd-creds', 'decrypt', '--name=' + GHCR_NAME, GHCR_FILE, '-')


def get_image(archive, *, use_saved=False):
    image = IMAGE
    if archive:
        require('arquivo_sha256' in RELEASE, 'Este pacote requer o GHCR.')
        image = RELEASE['tag']
        with archive.open('rb') as stream:
            require(hashlib.file_digest(stream, 'sha256').hexdigest() == RELEASE['arquivo_sha256'],
                    'A imagem transferida falhou na verificação de integridade.')
            stream.seek(0)
            if installed(image):
                require(output('docker', 'image', 'inspect', '--format', '{{.Id}}', image) ==
                        IMAGE.split('@')[1], 'A etiqueta local já está ocupada. Confira o Docker.')
            run('docker', 'image', 'load', stdin=stream)
    elif not installed(image):
        token = read_ghcr() if use_saved else ask_ghcr()
        try:
            ghcr_command(token, 'pull', image)
        except subprocess.CalledProcessError:
            if use_saved and GHCR_FILE.exists():
                print('Confira a conexão e a validade do token. Para substituí-lo, use --salvar-ghcr.', file=sys.stderr)
            raise
    result = output('docker', 'run', '--rm', '--pull', 'never', '--network', 'none',
                    '--entrypoint', 'sha256sum', image, '/opt/netlivre/manifest.json')
    require(result.split()[0] == RELEASE['inventario'], 'Inventário da imagem divergente.')
    return image


def docker_local():
    for key in list(os.environ):
        if key.startswith('COMPOSE_') or key in ('DOCKER_CONTEXT', 'DOCKER_HOST', 'DOCKER_DEFAULT_PLATFORM'):
            del os.environ[key]
    os.environ['DOCKER_HOST'] = 'unix:///var/run/docker.sock'


def check_https(compose, domain, local, samples=True):
    with tempfile.TemporaryDirectory() as tmp:
        curl = ['curl', '-q', '--silent', '--show-error', '--noproxy', '*', '--max-time', '35',
                '-o', '/dev/null', '-w', '%{http_code}']
        if local:
            ca = str(Path(tmp) / 'ca.crt')
            run(*compose, 'cp', 'web:/data/caddy/pki/authorities/local/root.crt', ca)
            curl.extend(['--cacert', ca])
        port = 18443 if local else 443
        pages = [(domain, '/', '200'), (domain, '/.env', '403'), ('minhaconta.' + domain, '/login', '200')]
        if samples:
            pages.append(('modelo1.' + domain, '/', '200'))
        for host, path, expected in pages:
            # A primeira conexão pode aguardar a emissão do certificado pelo Caddy.
            for attempt in range(1, 5):
                result = subprocess.run([*curl, '--connect-to', f'{host}:443:127.0.0.1:{port}',
                                         'https://' + host + path], capture_output=True, text=True)
                status = result.stdout.strip()
                if result.returncode == 0 and status == expected:
                    print(f'HTTPS {status} {host}{path}', flush=True)
                    break
                detail = f'curl {result.returncode}' if result.returncode else f'HTTP {status}'
                if attempt == 4 or (not result.returncode and status not in ('502', '503', '504')):
                    raise RuntimeError(f'{host}{path} — {detail}')
                print(f'HTTPS {host}{path} — {detail}. Nova tentativa em {attempt * 3}s.', flush=True)
                time.sleep(attempt * 3)


def show_password(root, compose, domain):
    # A senha segue por stdin até o PHP e volta apenas para o TTY, nunca no log do processo.
    admin = root / 'segredos/admin'
    if not admin.is_file() or admin.is_symlink():
        print('A senha inicial não está disponível. Use a senha atual do administrador.')
        return
    password = admin.read_text().strip()
    if not re.fullmatch('[0-9a-f]{64}', password):
        print('Formato da senha inicial inesperado. Nenhuma credencial foi alterada.')
        return
    verify = """require '/srv/app/_core/_includes/fast_config.php';
$db = new mysqli($fast_db_host, $fast_db_user, $fast_db_pass, $fast_db_name, $fast_db_port);
$user = $db->query("SELECT email,password FROM users WHERE id=1 AND level='1'")->fetch_assoc();
if (!$user || !password_verify(stream_get_contents(STDIN), $user['password'])) exit(3);
echo $user['email'];"""
    result = subprocess.run([*compose, 'exec', '-T', 'app', 'php8.5', '-r', verify],
                            input=password, capture_output=True, text=True)
    if result.returncode == 3:
        print('A senha inicial já mudou. Use a senha atual do administrador.')
        return
    if result.returncode or not result.stdout.isprintable():
        print('Não foi possível validar a senha inicial. Repita update.sh --finalizar.')
        return
    try:
        with open('/dev/tty', 'w', encoding='utf-8') as terminal:
            terminal.write(f'\nAcesso administrativo — https://{domain}/login/\n'
                           f'E-mail: {result.stdout}\nSenha inicial: {password}\n'
                           'Não compartilhe esta tela. Troque a senha após o primeiro acesso.\n')
    except OSError:
        print('Abra uma sessão SSH interativa e execute update.sh --finalizar para ver a senha.')


def finish(root, compose, domain, local, reveal=False, samples=True):
    pending = False
    try:
        check_https(compose, domain, local, samples)
        print(f'HTTPS verificado. Acesse https://{domain}/login/', flush=True)
    except (OSError, subprocess.CalledProcessError, RuntimeError) as error:
        pending = True
        print(f'Verificação HTTPS pendente — {error}. Não reinstale. Aguarde antes de acessar.')
        print(f'Confira docker compose -f {root}/compose.yaml logs --tail=60 web e repita update.sh --verificar.')
    if reveal:
        show_password(root, compose, domain)
    if pending:
        raise SystemExit(2)
NETLIVRES_acbf8f6f25134acd
    cat > 'instalar.py' <<'NETLIVRES_58f4ba604e2995ac'
#!/usr/bin/env python3
"""Instalação interna em uma VPS Linux amd64 nova."""
import argparse
import base64
import ipaddress
import json
import os
from pathlib import Path
import platform
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from comum import HERE, RELEASE, docker_local, finish, get_image, installed, output, require, run


def check_domain(domain):
    label = r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?'
    require(len(domain) <= 230 and re.fullmatch(rf'(?:{label}\.)+[a-z]{{2,63}}', domain),
            'Informe o domínio sem protocolo, porta, caminho ou asterisco.')
    for prefix in ['', 'www.', 'minhaconta.', 'modelo1.', 'teste-' + secrets.token_hex(6) + '.']:
        host = prefix + domain
        try:
            addresses = {item[4][0] for item in socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)}
        except socket.gaierror as exc:
            raise SystemExit(f'Falha de DNS para {host}. Confira os registros A de {domain} e *.{domain}.') from exc
        if not prefix:
            require(len(addresses) == 1, f'Use um único IPv4 público para {domain}, sem AAAA ou proxy.')
            ip = next(iter(addresses))
            address = ipaddress.ip_address(ip)
            require(address.version == 4 and address.is_global and not address.is_multicast,
                    'Use o IPv4 público da VPS.')
        require(addresses == {ip}, f'Confira o DNS de {host}. Este piloto exige A direto para {ip}, sem AAAA ou proxy.')
    return ip


def check_docker(project, ready):
    if ready:
        require(shutil.which('docker') and shutil.which('curl'), 'Instale Docker Engine, Compose v2 e curl.')
        version = output('docker', 'compose', 'version', '--short').lstrip('v')
        require(tuple(map(int, version.split('.')[:2])) >= (2, 24), 'Atualize o plugin Docker Compose.')
    require(output('docker', 'info', '--format', '{{.OSType}}/{{.Architecture}}') in
            {'linux/x86_64', 'linux/amd64'}, 'Use Docker local Linux amd64.')
    for command in [('ps', '-a'), ('volume', 'ls'), ('network', 'ls')]:
        names = output('docker', *command, '--filter', 'label=com.docker.compose.project=' + project, '-q')
        require(not names, f'Já existem recursos de {project}. Confira a instalação anterior.')
    volumes = output('docker', 'volume', 'ls', '-q').splitlines()
    require(not any(v.startswith(project + '_') for v in volumes), 'Há volumes com o mesmo prefixo.')


def preflight(project, root, ports, local):
    require(platform.system() == 'Linux' and platform.machine() == 'x86_64', 'Use Linux amd64.')
    require(not os.path.lexists(root), f'{root} já existe. Use o Compose instalado para diagnóstico ou reinício.')
    if not local:
        run('bash', HERE / 'ubuntu.sh', 'check')
        packages = output('dpkg-query', '-W', '-f=${Package} ${db:Status-Status}\\n').splitlines()
        conflicts = {'docker-ce', 'docker-ce-cli', 'containerd.io', 'podman-docker'}
        require(not any(name + ' installed' in packages for name in conflicts),
                'Outra distribuição do Docker está instalada. Use uma VPS limpa com Ubuntu 24.04.')
        print('O APT atualizará o Ubuntu e instalará Docker, Compose v2, Buildx, curl, certificados e Python 3.')
    if local or Path('/var/run/docker.sock').exists():
        check_docker(project, ready=local)
    elif Path('/var/lib/docker/volumes').exists():
        raise SystemExit('Volumes do Docker encontrados sem daemon ativo. Confira a instalação anterior.')
    for port in ports:
        with socket.socket() as sock:
            try:
                sock.bind(('127.0.0.1' if ports[0] != 80 else '', port))
            except OSError as exc:
                raise SystemExit(f'Porta TCP {port} indisponível. Verifique o servidor web atual.') from exc
    print('Espaço disponível na partição de destino:', shutil.disk_usage(root.parent).free // 2**20, 'MiB')


def configure(stage, project, domain, ip, image, local):
    data = stage / 'segredos'
    data.mkdir(mode=0o700)
    for name in ['root', 'migrador', 'app_pass', 'scheduler_pass', 'token', 'instancia', 'admin']:
        (data / name).write_text(secrets.token_hex(32) + '\n')
    (data / 'app_key').write_text('base64:' + base64.b64encode(secrets.token_bytes(32)).decode() + '\n')
    for user in ['app', 'scheduler', 'migrador']:
        password = user if user == 'migrador' else user + '_pass'
        config = f"""APP_ENV=production
APP_DEBUG=false
APP_DOMAIN={domain}
SERVER_IP={ip}
DB_HOST=db
DB_PORT=3306
DB_NAME=netlivre
DB_USER={user}
DB_PASSWORD_FILE=/run/secrets/{password}
APP_KEY_FILE=/run/secrets/app_key
CHAT_PRIVATE_DIR=/var/lib/netlivre/chat
"""
        if user == 'app':
            config += 'EXTERNAL_TOKEN_FILE=/run/secrets/token\n'
        (data / (user + '.env')).write_text(config)
    # Cada UID no contêiner precisa ler os secrets montados. No host os pais são 0700.
    for item in data.iterdir():
        item.chmod(0o444)

    compose = (HERE / 'compose.yaml').read_text()
    substitutions = {
        'name: netlivre-piloto': 'name: ' + project,
        'image: netlivre:piloto': 'image: ' + image,
        'APP_DOMAIN: netlivre.test': 'APP_DOMAIN: "' + domain + '"',
        '127.0.0.1:8088:80': '127.0.0.1:18088:80' if local else '80:80',
        '127.0.0.1:8443:443': '127.0.0.1:18443:443' if local else '443:443',
    }
    for old, new in substitutions.items():
        require(compose.count(old) == 1, 'Modelo Compose incompatível — ' + old)
        compose = compose.replace(old, new)
    require(compose.count('${PILOTO_DIR:?}') == 10, 'Revise os segredos do Compose.')
    (stage / 'compose.yaml').write_text(compose.replace('${PILOTO_DIR:?}', './segredos'))
    caddy = (HERE / 'Caddyfile').read_text()
    require(caddy.count('tls internal {') == 1, 'Revise a política TLS do Caddy.')
    if not local:
        caddy = caddy.replace('tls internal {', 'tls {').replace('\tskip_install_trust\n', '')
    (stage / 'Caddyfile').write_text(caddy)
    shutil.copyfile(HERE / 'usuarios.sh', stage / 'usuarios.sh')
    (stage / 'usuarios.sh').chmod(0o644)
    shutil.copyfile(HERE / 'release.json', stage / 'release.json')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dominio', nargs='?', help='Domínio principal da VPS')
    parser.add_argument('email', nargs='?', help='E-mail do superadmin')
    parser.add_argument('--verificar', action='store_true', help='Conferir os requisitos sem instalar')
    parser.add_argument('--arquivo', type=Path, help='Imagem local netlivre-imagem.tar.gz em vez do GHCR')
    parser.add_argument('--teste-local', type=Path, metavar='PASTA', help='Ensaio isolado em loopback')
    args = parser.parse_args()
    os.umask(0o077)
    local = args.teste_local is not None
    if (args.dominio is None) != (args.email is None) or (local and args.dominio is not None):
        parser.error('Informe domínio e e-mail juntos, fora do modo de teste local.')
    require(local or args.verificar or os.geteuid() == 0, 'Execute na VPS com sudo.')
    require(sys.version_info >= (3, 11), 'Use Python 3.11 ou superior.')
    docker_local()
    root = args.teste_local.absolute() if local else Path('/opt/netlivres')
    project = 'netlivre-vps-teste' if local else 'netlivre-vps'
    if not local:
        require(args.verificar or sys.stdin.isatty(), 'Abra uma sessão SSH interativa para instalar.')
        domain = (args.dominio if args.dominio is not None else input('Domínio da VPS: ')).strip().lower().rstrip('.')
        email = (args.email if args.email is not None else input('E-mail do superadmin: ')).strip()
        require(len(email) <= 255 and re.fullmatch(r'[a-zA-Z0-9_+.-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}', email)
                and '..' not in email and not email.startswith('.') and '.@' not in email, 'E-mail inválido.')
        ip = check_domain(domain)
        print(f'DNS de {domain} e *.{domain} conferido. Verifique se {ip} é o IPv4 desta VPS.')
    preflight(project, root, (18088, 18443) if local else (80, 443), local)
    if args.verificar:
        print('Pré-requisitos verificados. Nenhuma instalação iniciada.')
        return
    if local:
        domain, ip, email = 'netlivre.test', '127.0.0.1', 'admin@netlivre.test'
    else:
        print(f'Netlivres {RELEASE["versao"]} em {root}, https://{domain}, {ip}, administrador {email}.')
        print('O site ficará público em 80/443. Banco e demais serviços ficam internos.')
        print('O apt-get upgrade pode reiniciar serviços. A VPS não será reiniciada automaticamente pelo instalador.')
        require(input('Para continuar, digite INSTALAR: ') == 'INSTALAR', 'Cancelado.')
        run('bash', HERE / 'ubuntu.sh', 'install')
        check_docker(project, ready=True)

    image = get_image(args.arquivo)
    with tempfile.TemporaryDirectory(dir=root.parent) as tmp:
        stage = Path(tmp)
        configure(stage, project, domain, ip, image, local)
        check = ['docker', 'compose', '--env-file', '/dev/null', '-f', stage/'compose.yaml']
        config = json.loads(output(*check, 'config', '--format', 'json'))
        for service in ('db', 'web'):
            ref = config['services'][service]['image']
            require('@sha256:' in ref, 'O pacote requer imagens fixadas por digest.')
            if not installed(ref):
                run('docker', 'pull', ref)
        run('docker', 'run', '--rm', '--network', 'none', '--pull', 'never',
            '-v', f'{stage}/Caddyfile:/etc/caddy/Caddyfile:ro', '-e', 'APP_DOMAIN=' + domain,
            ref, 'caddy', 'validate', '--config', '/etc/caddy/Caddyfile')
        # Reservar o destino sem substituir uma instalação concorrente.
        root.mkdir(mode=0o700)
        stage.rename(root)
    compose = ['docker', 'compose', '--env-file', '/dev/null', '-f', root/'compose.yaml']
    print(f'Configuração preservada em {root}. Em caso de falha, confira docker compose ps -a e logs nessa pasta.')
    admin = root / 'segredos/admin'
    run(*compose, 'up', '-d', '--pull', 'never', '--wait', '--wait-timeout', '180', 'db')
    run(*compose, 'run', '--rm', '--no-deps', '-T', '-v', f'{admin}:/run/secrets/admin:ro',
        '-e', 'NETLIVRE_ADMIN_PASSWORD_FILE=/run/secrets/admin', '-e', 'NETLIVRE_ADMIN_EMAIL=' + email,
        'init', 'install')
    run(*compose, 'up', '-d', '--pull', 'never', '--wait', '--wait-timeout', '180')
    print('Banco inicializado e serviços ativos. Instalação concluída.', flush=True)
    finish(root, compose, domain, local, reveal=not local)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, EOFError, subprocess.CalledProcessError) as error:
        sys.exit(f'Instalação interrompida — {error}')
NETLIVRES_58f4ba604e2995ac
    cat > 'ubuntu.sh' <<'NETLIVRES_cac629b509cd0819'
#!/usr/bin/env bash
# Provisionamento da VPS dedicada. Nunca alterar permissões do socket ou o grupo docker.
set -euo pipefail

ubuntu_check() {
    # shellcheck source=/dev/null
    . /etc/os-release
    if [[ ${ID:-} != ubuntu || ${VERSION_ID:-} != 24.04 || $(dpkg --print-architecture) != amd64 ]]; then
        echo 'Use uma VPS limpa com Ubuntu 24.04 LTS amd64.' >&2
        return 1
    fi
    if [[ ! -d /run/systemd/system || ! -x /usr/bin/systemctl ]]; then
        echo 'O instalador precisa de uma VPS com systemd ativo.' >&2
        return 1
    fi
    if [[ -e /opt/netlivres || -L /opt/netlivres ]]; then
        echo 'Já existe /opt/netlivres. Confira a instalação atual.' >&2
        return 1
    fi
}

ubuntu_packages() (
    # O instalador usa 077 para segredos, mas o APT requer permissões de sistema normais.
    umask 022
    export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a
    local apt=(apt-get -o DPkg::Lock::Timeout=300 -o Acquire::Retries=3
        -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
    "${apt[@]}" -o APT::Update::Error-Mode=any update
    if [[ $1 == python ]]; then
        "${apt[@]}" -y --no-remove install python3
        return
    fi
    local packages=(ca-certificates curl python3 docker.io docker-compose-v2 docker-buildx)
    # Verificar disponibilidade sem remover nenhum pacote instalado pelo provedor.
    "${apt[@]}" -s --no-remove install "${packages[@]}" >/dev/null
    "${apt[@]}" -y --no-remove --with-new-pkgs upgrade
    "${apt[@]}" -y --no-remove install "${packages[@]}"
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    ubuntu_check
    case ${1:-} in
        check) exit 0 ;;
        python|install) ;;
        *) exit 2 ;;
    esac
    [[ $EUID == 0 ]] || { echo 'Execute com sudo.' >&2; exit 1; }
    ubuntu_packages "$1" </dev/null
    if [[ $1 == install ]]; then
        systemctl enable --now docker.service
        systemctl is-active --quiet docker.service
        if [[ -e /var/run/reboot-required ]]; then
            echo 'O Ubuntu solicitou reinicialização. Reinicie a VPS após a instalação e confira os serviços.'
        fi
    fi
fi
NETLIVRES_cac629b509cd0819
    cat > 'compose.yaml' <<'NETLIVRES_96766fd57eb247fe'
name: netlivre-piloto

x-php: &php
  image: netlivre:piloto
  pull_policy: never
  read_only: true
  tmpfs:
    - /tmp
  environment:
    APP_ENV_FILE: /run/secrets/runtime
  volumes:
    - administracao:/srv/app/storage/administracao
    - lojas:/srv/app/storage/estabelecimentos
    - marcas:/srv/app/storage/whitelabel
    - logs:/srv/app/storage/logs
    - limites:/srv/app/storage/api_rate
    - chat:/var/lib/netlivre/chat
    - sessoes:/var/lib/netlivre/sessions
    - temporarios:/var/lib/netlivre/tmp

services:
  db:
    image: mariadb:10.11@sha256:c337adf7a93246ddfda55015e45c8c7a0c7cb04674e4fcde7f8c471dd4f1cf71
    restart: unless-stopped
    environment:
      TZ: America/Sao_Paulo
      MARIADB_DATABASE: netlivre
      MARIADB_USER: migrador
      MARIADB_PASSWORD_FILE: /run/secrets/migrador
      MARIADB_ROOT_PASSWORD_FILE: /run/secrets/root
      MARIADB_ROOT_HOST: localhost
    command: ["--character-set-server=utf8mb4", "--collation-server=utf8mb4_unicode_ci"]
    secrets: [root, migrador, app_pass, scheduler_pass]
    volumes:
      - banco:/var/lib/mysql
      - ./usuarios.sh:/docker-entrypoint-initdb.d/01-usuarios.sh:ro
    networks: [banco]
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 5s
      timeout: 5s
      retries: 30

  init:
    <<: *php
    user: "0:0"
    entrypoint: ["/bin/bash", "/opt/netlivre/volumes.sh"]
    command: ["verify"]
    depends_on:
      db:
        condition: service_healthy
    networks: [banco]
    secrets:
      - source: migrador_env
        target: runtime
      - migrador
      - app_key
      - instancia
    volumes:
      - administracao:/srv/app/storage/administracao
      - lojas:/srv/app/storage/estabelecimentos
      - marcas:/srv/app/storage/whitelabel
      - logs:/srv/app/storage/logs
      - limites:/srv/app/storage/api_rate
      - chat:/var/lib/netlivre/chat
      - sessoes:/var/lib/netlivre/sessions
      - temporarios:/var/lib/netlivre/tmp
      - estado:/var/lib/netlivre/state
      - publicos:/srv/releases

  app:
    <<: *php
    restart: unless-stopped
    depends_on:
      init:
        condition: service_completed_successfully
    networks: [banco, web]
    secrets:
      - source: app_env
        target: runtime
      - app_pass
      - app_key
      - token
    healthcheck:
      test: ["CMD-SHELL", "SCRIPT_FILENAME=/opt/netlivre/health.php REQUEST_METHOD=GET cgi-fcgi -bind -connect 127.0.0.1:9000 | grep -qx pronto"]
      interval: 10s
      timeout: 5s
      retries: 6

  scheduler:
    <<: *php
    restart: unless-stopped
    depends_on:
      app:
        condition: service_healthy
    networks: [banco, saida]
    secrets:
      - source: scheduler_env
        target: runtime
      - scheduler_pass
      - app_key
    command: ["/bin/bash", "/opt/netlivre/scheduler.sh"]
    healthcheck:
      test: ["CMD-SHELL", "find /tmp/eventos-ok -mmin -3 | grep -q eventos-ok"]
      interval: 30s
      timeout: 5s
      retries: 3

  web:
    image: caddy:2-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0
    restart: unless-stopped
    depends_on:
      app:
        condition: service_healthy
    ports:
      - "127.0.0.1:8088:80"
      - "127.0.0.1:8443:443"
    networks: [web]
    environment:
      APP_DOMAIN: netlivre.test
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - publicos:/srv/releases:ro
      - administracao:/srv/app/storage/administracao:ro
      - lojas:/srv/app/storage/estabelecimentos:ro
      - marcas:/srv/app/storage/whitelabel:ro
      - certificados:/data
      - caddy_config:/config

networks:
  banco:
    internal: true
  web:
  saida:

volumes:
  banco:
  estado:
  publicos:
  administracao:
  lojas:
  marcas:
  logs:
  limites:
  chat:
  sessoes:
  temporarios:
  certificados:
  caddy_config:

secrets:
  root:
    file: ${PILOTO_DIR:?}/root
  migrador:
    file: ${PILOTO_DIR:?}/migrador
  app_pass:
    file: ${PILOTO_DIR:?}/app_pass
  scheduler_pass:
    file: ${PILOTO_DIR:?}/scheduler_pass
  app_key:
    file: ${PILOTO_DIR:?}/app_key
  token:
    file: ${PILOTO_DIR:?}/token
  instancia:
    file: ${PILOTO_DIR:?}/instancia
  app_env:
    file: ${PILOTO_DIR:?}/app.env
  scheduler_env:
    file: ${PILOTO_DIR:?}/scheduler.env
  migrador_env:
    file: ${PILOTO_DIR:?}/migrador.env
NETLIVRES_96766fd57eb247fe
    cat > 'Caddyfile' <<'NETLIVRES_51fb050547243207'
{
	admin off
	skip_install_trust
	on_demand_tls {
		ask http://127.0.0.1:8089/api/internal/check_domain.php
	}
}

(fpm) {
	reverse_proxy app:9000 {
		transport fastcgi {
			root /srv/app
			split .php
		}
	}
}

http://127.0.0.1:8089 {
	bind 127.0.0.1
	handle /api/internal/check_domain.php {
		import fpm
	}
	respond 403
}

https:// {
	tls internal {
		on_demand
	}
	root * /srv/releases/current
	encode gzip zstd

	@private path_regexp private (?i)(?:^|/)\.|^/(?:db|info|vendor|_core/_includes|api/internal|storage/(?:logs|api_rate))(?:/|$)|^/(?:cron|consulta|mp)\.php|^/api/v1/_|\.(?:sql|log|backup|bkp|ini|phar)$|^/composer\.(?:json|lock)$
	@media path_regexp media ^/storage/(?:administracao/(?:models|publicidade)|estabelecimentos|whitelabel)/.+\.(?:png|jpe?g|webp|gif|avif|ico)$
	@asset {
		file {path}
		not path *.php */
	}
	@account host minhaconta.{$APP_DOMAIN}
	@script {
		path *.php
		file {path}
	}
	@directory file {path}/index.php
	@virtual {
		host {$APP_DOMAIN} www.{$APP_DOMAIN}
		path /vitrine /vitrine/ /marketplace /marketplace/* /localizacao /localizacao/*
	}
	route {
		respond @private 403
		handle @media {
			root * /srv/app
			file_server
		}
		respond /storage/* 404
		file_server @asset
		handle /api/v1/* {
			rewrite * /api/v1/index.php
			import fpm
		}
		handle @account {
			rewrite * /index.php?insubdominio=minhaconta&inrouter={path}&{query}
			import fpm
		}
		handle @virtual {
			rewrite * /index.php?inrouter={path}&{query}
			import fpm
		}
		handle @script {
			import fpm
		}
		@unknownPhp path *.php
		respond @unknownPhp 404
		handle @directory {
			rewrite * {http.matchers.file.relative}
			import fpm
		}
		rewrite * /index.php?inrouter={path}&{query}
		import fpm
	}
}
NETLIVRES_51fb050547243207
    cat > 'usuarios.sh' <<'NETLIVRES_0ba8ebcdcf5c4ed9'
# O entrypoint oficial do MariaDB carrega este arquivo na criação do volume.
(
    set -eu
    app_pass=$(cat /run/secrets/app_pass)
    scheduler_pass=$(cat /run/secrets/scheduler_pass)
    case "$app_pass$scheduler_pass" in *[!a-f0-9]*) exit 1 ;; esac
    test "${#app_pass}" = 64
    test "${#scheduler_pass}" = 64
    MYSQL_PWD=$(cat /run/secrets/root) mariadb --protocol=socket -uroot --database=netlivre <<SQL
CREATE USER 'app'@'%' IDENTIFIED BY '$app_pass';
CREATE USER 'scheduler'@'%' IDENTIFIED BY '$scheduler_pass';
GRANT SELECT,INSERT,UPDATE,DELETE ON netlivre.* TO 'app'@'%';
GRANT SELECT,INSERT,UPDATE,DELETE,CREATE TEMPORARY TABLES ON netlivre.* TO 'scheduler'@'%';
SQL
)
NETLIVRES_0ba8ebcdcf5c4ed9

    if [[ "$1" == --verificar ]]; then
        command -v python3 >/dev/null || { echo 'Python 3 ausente. O instalador poderá instalá-lo via APT.' >&2; exit 1; }
        python3 -I instalar.py "$@" </dev/null
    else
        [[ $EUID == 0 ]] || { echo 'Execute na VPS com sudo.' >&2; exit 1; }
        # O stdin inicial do Bash contém o script enviado pelo curl.
        exec </dev/tty
        if ! command -v python3 >/dev/null; then
            bash ubuntu.sh check
            read -r -p 'Python 3 ausente. Digite PYTHON para atualizar o índice APT e instalar Python 3: ' reply
            [[ "$reply" == PYTHON ]] || exit 1
            bash ubuntu.sh python
        fi
        python3 -I instalar.py "$@"
    fi
)

# Só chamar o instalador após receber a função inteira.
netlivres_install "$@"

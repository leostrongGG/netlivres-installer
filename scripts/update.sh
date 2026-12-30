#!/usr/bin/env bash
# Atualizador Netlivres. Uso: bash update.sh [--verificar | --finalizar | --salvar-ghcr | --remover-ghcr]
set -euo pipefail
umask 077

netlivres_update() (
    if (( $# > 1 )); then echo 'Informe somente uma opção.' >&2; exit 2; fi
    case "${1:-}" in
        --help|-h)
            echo 'Uso: bash update.sh [--verificar | --finalizar | --salvar-ghcr | --remover-ghcr]'
            echo '--salvar-ghcr guarda ou substitui a credencial de leitura. --remover-ghcr remove a cópia local.'
            echo 'Sem opção, consulta a versão publicada e exige ATUALIZAR para aplicá-la.'
            echo '--verificar apenas confere os serviços. --finalizar também mostra a senha inicial válida no terminal.'
            exit 0 ;;
        ''|--verificar|--finalizar|--salvar-ghcr|--remover-ghcr) ;;
        *) echo 'Opção inválida. Use --help.' >&2; exit 2 ;;
    esac
    [[ $EUID == 0 ]] || { echo 'Execute na VPS com sudo.' >&2; exit 1; }
    work=$(mktemp -d /tmp/netlivres-update.XXXXXXXX)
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
    cat > 'atualizar.py' <<'NETLIVRES_ebb38fb23a710c29'
#!/usr/bin/env python3
"""Atualiza manualmente a aplicação com backup e migrações explicitamente homologadas."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from comum import GHCR_FILE, RELEASE, check_https, docker_local, finish, get_image, output, require, run, save_ghcr

HORARIO = 'db/migrations/2026-12-26_001_horario_24h.sql'
HORARIO_SHA = '77289ba1316d2c94c5bb5cc485fbedfd4cad556af3009ff6efbab548d21f4a94'
CAPA_DESKTOP = 'db/migrations/2026-12-28_001_capa_desktop.sql'
CAPA_DESKTOP_SHA = 'f81736802a1301e9a2f5b0f6992b98f7863c62f734fd2b40f5eaddebad8a0ec8'
BANNERS_SEM_VIDEO = 'db/migrations/2026-12-30_001_banners_remover_video_link.sql'
BANNERS_SEM_VIDEO_SHA = '4107676cbbfe6d055582c50198e964718127e34fad5c54979ddeee1e3447b2eb'
CATEGORIAS_MAIOR_18 = 'db/migrations/2026-12-30_002_categorias_maior_18.sql'
CATEGORIAS_MAIOR_18_SHA = '94b380c16cfb70bf67203f589e4d0ac7e3396bc31be480ee1819f93ef78ff896'
REVIEWED_MIGRATIONS = (
    (HORARIO, HORARIO_SHA, '24h'),
    (CAPA_DESKTOP, CAPA_DESKTOP_SHA, 'capa-desktop'),
    (BANNERS_SEM_VIDEO, BANNERS_SEM_VIDEO_SHA, 'banners-sem-video'),
    (CATEGORIAS_MAIOR_18, CATEGORIAS_MAIOR_18_SHA, 'categorias-maior-18'),
)


def version(value):
    match = re.fullmatch(r'(\d+)\.(\d+)\.(\d+)(?:-rc\.(\d+))?', value)
    require(match, 'Versão desconhecida. Confira release.json.')
    major, minor, patch, rc = match.groups()
    return int(major), int(minor), int(patch), rc is None, int(rc or 0)


def target_change(current, target):
    for release in (current, target):
        require(re.fullmatch(r'ghcr\.io/leostronggg/netlivre@sha256:[a-f0-9]{64}', release['imagem'])
                and re.fullmatch('[a-f0-9]{64}', release['inventario']), 'Identificação da imagem inválida.')
    old, new = version(current['versao']), version(target['versao'])
    if new == old:
        require(all(current[k] == target[k] for k in ('imagem', 'inventario')),
                'A mesma versão aponta para outro conteúdo. Operação bloqueada.')
    return new > old


def runtime(compose, project, current):
    config = json.loads(output(*compose, 'config', '--format', 'json'))
    services = config['services']
    require(config['name'] == project, 'Projeto Compose divergente.')
    image = services['app']['image']
    require(image in (current['imagem'], current.get('tag')) and
            all(services[name]['image'] == image for name in ('scheduler', 'init')),
            'As imagens do Compose divergem da versão instalada.')
    domain = services['web']['environment']['APP_DOMAIN']
    require(re.fullmatch(r'[a-z0-9.-]+', domain), 'Domínio inválido no Compose.')
    ids = output(*compose, 'ps', '-a', '-q').splitlines()
    require(ids, 'Nenhum serviço encontrado. Confira a instalação.')
    # Selecionar somente estado e imagem, sem imprimir os ambientes.
    fmt = '{{index .Config.Labels "com.docker.compose.service"}} {{.Image}} {{json .State}}'
    states = {}
    expected = output('docker', 'image', 'inspect', '--format', '{{.Id}}', image)
    for line in output('docker', 'inspect', '--format', fmt, *ids).splitlines():
        name, actual, state = line.split(' ', 2)
        state = json.loads(state)
        if name in ('init', 'scheduler', 'app'):
            require(actual == expected, f'Imagem ativa divergente em {name}.')
        if name == 'init':
            states[name] = state['Status'] == 'exited' and state['ExitCode'] == 0
        else:
            states[name] = state['Status'] == 'running' and state.get('Health', {}).get('Status', 'healthy') == 'healthy'
    for service in ('db', 'init', 'app', 'scheduler', 'web'):
        require(states.get(service), f'Serviço {service} indisponível. Confira docker compose ps -a e logs.')
    digest = output(*compose, 'exec', '-T', 'app', 'sha256sum', '/opt/netlivre/manifest.json').split()[0]
    require(digest == current['inventario'], 'Inventário da aplicação em execução divergente.')
    return domain, image


def db_files(manifest, expected):
    require(hashlib.sha256(manifest).hexdigest() == expected, 'Inventário incompatível.')
    files = {k: v for k, v in json.loads(manifest).items() if k.startswith('db/')}
    require('db/schema.sql' in files, 'Schema ausente.')
    return files


def compatibility(compose, current, new_image):
    path = '/opt/netlivre/manifest.json'
    old = subprocess.check_output([*compose, 'exec', '-T', 'app', 'cat', path])
    new = subprocess.check_output(['docker', 'run', '--rm', '--network', 'none', '--pull', 'never',
                                   '--entrypoint', 'cat', new_image, path])
    before = db_files(old, current['inventario'])
    after = db_files(new, RELEASE['inventario'])
    if before == after:
        return ()
    added = []
    started = False
    for sql, sha, slug in REVIEWED_MIGRATIONS:
        if sql in before:
            require(not started and before[sql] == sha,
                    'A versão exige uma atualização de banco separada. Nenhum serviço foi interrompido.')
        else:
            started = True
            if sql in after:
                added.append((sql, sha, slug))
    expected = {**before, **{sql: sha for sql, sha, _ in added}}
    # Se uma migração revisada intermediária estiver ausente enquanto uma posterior entrou, bloqueia.
    missing_middle = False
    seen_missing_in_after = False
    for sql, _, _ in REVIEWED_MIGRATIONS:
        if sql not in before:
            if sql not in after:
                seen_missing_in_after = True
            elif seen_missing_in_after:
                missing_middle = True
    require(added and not missing_middle and after == expected,
            'A versão exige uma atualização de banco separada. Nenhum serviço foi interrompido.')
    return tuple(slug for _, _, slug in added)


def save(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        stream.write(data)
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(stream.name, path)


def backup(compose, directory):
    print('Salvando banco e arquivos persistentes em', directory, flush=True)
    dump = 'export MYSQL_PWD="$(cat /run/secrets/root)"; exec mariadb-dump -uroot --protocol=socket ' \
           '--single-transaction --quick --triggers --routines --events --hex-blob --databases netlivre'
    with (directory / 'banco.sql').open('xb') as stream:
        run(*compose, 'exec', '-T', 'db', 'sh', '-ec', dump, stdout=stream)
    require((directory / 'banco.sql').stat().st_size > 1024, 'Backup SQL incompleto.')
    archive = directory / 'dados.tar.gz'
    with archive.open('xb') as stream:
        run(*compose, 'run', '--rm', '-T', '--no-deps', '--entrypoint', 'tar', 'init', '-czf', '-',
            '-C', '/', 'srv/app/storage', 'var/lib/netlivre/chat', 'var/lib/netlivre/state',
            'var/lib/netlivre/sessions', stdout=stream)
    run('tar', '-tzf', archive, stdout=subprocess.DEVNULL)
    (directory / 'backup-ok').touch()


def activate(compose, previous, action='refresh'):
    run(*compose, 'run', '--rm', '-T', '--no-deps', 'init', action, previous)


def start(compose):
    run(*compose, 'up', '-d', '--pull', 'never', '--wait', '--wait-timeout', '180')


def upgrade(root, compose, current, image, domain, local):
    target = get_image(None, use_saved=not local)
    migrate = compatibility(compose, current, target)
    yaml, metadata = root / 'compose.yaml', root / 'release.json'
    original, before = yaml.read_bytes(), metadata.read_bytes()
    needle = f'  image: {image}\n'.encode()
    require(original.count(needle) == 1, 'O modelo Compose foi alterado. Confira a imagem da aplicação.')
    changed = original.replace(needle, f'  image: {target}\n'.encode())
    backups = root / 'backups'
    backups.mkdir(exist_ok=True, mode=0o700)
    directory = Path(tempfile.mkdtemp(prefix=current['versao'] + '-', dir=backups))
    for name in ('compose.yaml', 'release.json', 'Caddyfile', 'usuarios.sh'):
        shutil.copyfile(root / name, directory / name)
    print('Espaço livre para backup:', shutil.disk_usage(directory).free // 2**20, 'MiB')
    pending = root / 'atualizacao-pendente'
    save(pending, str(directory).encode())
    swapped = False
    attempted = False
    try:
        run(*compose, 'stop', '-t', '90', 'web', 'scheduler', 'app')
        if migrate:
            run(*compose, 'run', '--rm', '-T', '--no-deps', 'init', 'verify')
        backup(compose, directory)
        save(yaml, changed)
        swapped = True
        run(*compose, 'config', '--quiet')
        if migrate:
            steps = ('24h',) if migrate is True else tuple(migrate)
            suffix = '-'.join(steps)
            print(f'Aplicando migrações homologadas ({suffix}) após o backup.', flush=True)
            attempted = suffix
            activate(compose, current['inventario'], f'upgrade-{suffix}')
        else:
            activate(compose, current['inventario'])
        start(compose)
        runtime(compose, 'netlivre-vps-teste' if local else 'netlivre-vps', RELEASE)
        check_https(compose, domain, local, samples=False)
        save(metadata, (json.dumps(RELEASE, indent=2) + '\n').encode())
    except (Exception, SystemExit, KeyboardInterrupt):
        print('Atualização interrompida. Retomando a versão anterior.', file=sys.stderr)
        if swapped:
            run(*compose, 'stop', '-t', '90', 'web', 'scheduler', 'app')
            if attempted:
                # Usar a imagem nova enquanto o Compose ainda aponta para ela.
                # Se já houver dados incompatíveis, manter o marcador para recuperação assistida.
                suffix = '24h' if attempted is True else attempted
                activate(compose, current['inventario'], f'revert-{suffix}')
            save(yaml, original)
            save(metadata, before)
            try:
                activate(compose, RELEASE['inventario'])
            except subprocess.CalledProcessError:
                # Se refresh falhou antes de gravar o estado, ele ainda pertence à versão anterior.
                run(*compose, 'run', '--rm', '-T', '--no-deps', 'init', 'verify')
        start(compose)
        pending.unlink()
        print('Serviços anteriores retomados. Confira o HTTPS com --verificar.', file=sys.stderr)
        raise
    pending.unlink()
    print('Atualização concluída.', RELEASE['versao'])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument('--salvar-ghcr', action='store_true', help='Validar e guardar ou substituir a credencial de leitura')
    modes.add_argument('--remover-ghcr', action='store_true', help='Remover a credencial de leitura desta VPS')
    modes.add_argument('--verificar', action='store_true', help='Conferir a versão e o HTTPS sem atualizar')
    modes.add_argument('--finalizar', action='store_true', help='Reverificar a instalação e exibir a senha inicial no terminal')
    parser.add_argument('--teste-local', type=Path, help=argparse.SUPPRESS)
    args = parser.parse_args()
    local = args.teste_local is not None
    root = args.teste_local.absolute() if local else Path('/opt/netlivres')
    project = 'netlivre-vps-teste' if local else 'netlivre-vps'
    os.umask(0o077)
    docker_local()
    require(os.geteuid() == 0 or local, 'Execute com sudo na VPS.')
    if args.salvar_ghcr or args.remover_ghcr:
        require(not local, 'Gerenciamento de credenciais disponível apenas na VPS.')
        if args.remover_ghcr:
            GHCR_FILE.unlink(missing_ok=True)
            print('Credencial local removida. A revogação no GitHub é independente.')
        else:
            save_ghcr()
        return
    require(root.is_dir() and not root.is_symlink() and (local or root.stat().st_uid == 0)
            and not root.stat().st_mode & 0o077, f'Confira o diretório privado {root}. Não reinstale.')
    lock = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit('Já existe uma atualização em andamento.')
    require(not (root / 'atualizacao-pendente').exists(),
            'Operação anterior incompleta. Confira o backup indicado em atualizacao-pendente antes de prosseguir.')
    compose = ['docker', 'compose', '--env-file', '/dev/null', '-f', root / 'compose.yaml']
    current = json.loads((root / 'release.json').read_text())
    domain, image = runtime(compose, project, current)
    print(f'Netlivres {domain} — instalado {current["versao"]}, versão publicada {RELEASE["versao"]}.')
    if args.finalizar:
        finish(root, compose, domain, local, reveal=True)
        return
    available = target_change(current, RELEASE)
    if not available or args.verificar:
        print('Atualização disponível.' if available else 'Nenhuma versão mais nova disponível.')
        finish(root, compose, domain, local, samples=False)
        return
    require(sys.stdin.isatty(), 'Use um terminal SSH interativo para atualizar.')
    print('Será feito backup com interrupção temporária da aplicação. A atualização pode incluir a migração de horários 24h. Preserve cópia externa dos dados e chaves.')
    require(input('Para prosseguir, digite ATUALIZAR: ') == 'ATUALIZAR', 'Cancelado.')
    upgrade(root, compose, current, image, domain, local)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, KeyError, EOFError, subprocess.CalledProcessError) as error:
        sys.exit(f'Confira o estado em /opt/netlivres antes de prosseguir — {error}')
NETLIVRES_ebb38fb23a710c29

    if [[ "${1:-}" == --verificar ]]; then
        python3 -I atualizar.py "$@" </dev/null
    else
        python3 -I atualizar.py "$@" </dev/tty
    fi
)

netlivres_update "$@"

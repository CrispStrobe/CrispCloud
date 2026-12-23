"""Isolated SFTP fixture with explicit removal/write opt-ins.

Requires paramiko; never uses OS accounts. By default all writes are denied.
--allow-remove permits unlink/rmdir; --allow-write permits open/write/mkdir.
Neither option permits following a path outside the fixture root.

--faults-json supplies optional deterministic protocol responses, for example:
{"status": {"readlink": {"*": 8}, "stat": {"/link": 3}}}.
Keys are SFTP operations and remote paths; "*" applies to any path.
"""
import argparse
import base64
import errno
import hashlib
import json
import os
from pathlib import Path
import posixpath
import socket
import stat
import threading
import paramiko

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('root')
parser.add_argument('auth_mode', nargs='?', default='password')
parser.add_argument('--allow-remove', action='store_true')
parser.add_argument('--allow-write', action='store_true')
parser.add_argument('--faults-json', default='{}')
options = parser.parse_args()
root = Path(options.root).resolve()
auth_mode = options.auth_mode
allow_remove = options.allow_remove
allow_write = options.allow_write
faults = json.loads(options.faults_json)
if not isinstance(faults, dict):
    parser.error('--faults-json must be an object')
for operation, paths in faults.get('status', {}).items():
    if operation not in ('list_folder', 'stat', 'lstat', 'readlink', 'open',
                         'fstat', 'read', 'write', 'remove', 'rmdir', 'mkdir'):
        parser.error('unknown fault operation: ' + operation)
    if not isinstance(paths, dict) or any(type(code) is not int or not 1 <= code <= 8
                                         for code in paths.values()):
        parser.error('status faults must map remote paths to SFTP error codes 1..8')
for path, attrs in faults.get('readdir_attrs', {}).items():
    if not isinstance(attrs, dict) or set(attrs) - {'mode', 'size'}:
        parser.error('readdir_attrs entries must contain mode and/or size')
    if any(value is not None and type(value) is not int for value in attrs.values()):
        parser.error('readdir_attrs values must be integers or null')
for path, names in faults.get('readdir_extra', {}).items():
    if not isinstance(names, list) or any(not isinstance(name, str) for name in names):
        parser.error('readdir_extra entries must be lists of names')

def operation_status(operation, path):
    paths = faults.get('status', {}).get(operation, {})
    return paths.get(path, paths.get('*'))
interactive = auth_mode in ('interactive', 'interactive-openssh')
# OpenSSH with PAM prefixes the prompt with the account: "(user@host) Password: ".
interactive_prompt = '(reader@127.0.0.1) Password: ' if auth_mode == 'interactive-openssh' else 'Password: '
client_key = None
if auth_mode == 'publickey':
    client_key = paramiko.RSAKey.generate(2048)
    client_key.write_private_key_file(str(root / 'fixture-key'), password='fixture-passphrase')
    client_key.write_private_key_file(str(root / 'fixture-key-plain'))
    paramiko.RSAKey.generate(2048).write_private_key_file(str(root / 'fixture-key-untrusted'))
key = paramiko.RSAKey.generate(2048)
listener = socket.socket()
listener.bind(('127.0.0.1', 0))
listener.listen(8)
auth_requests = 0
lock = threading.Lock()

class Auth(paramiko.ServerInterface):
    def check_auth_password(self, username, password):
        global auth_requests
        with lock:
            auth_requests += 1
            (root / 'auth-count').write_text(str(auth_requests))
        return paramiko.AUTH_SUCCESSFUL if username == 'reader' and password == 'fixture-password' else paramiko.AUTH_FAILED
    def get_allowed_auths(self, username):
        return 'keyboard-interactive' if interactive else auth_mode
    def check_auth_publickey(self, username, offered):
        global auth_requests
        with lock:
            auth_requests += 1
            (root / 'auth-count').write_text(str(auth_requests))
        return paramiko.AUTH_SUCCESSFUL if username == 'reader' and client_key is not None and offered.asbytes() == client_key.asbytes() else paramiko.AUTH_FAILED
    def check_auth_interactive(self, username, submethods):
        self.username = username
        return paramiko.InteractiveQuery('', '', (interactive_prompt, False))
    def check_auth_interactive_response(self, responses):
        return self.check_auth_password(self.username, responses[0] if len(responses) == 1 else '')
    def check_channel_request(self, kind, channel_id):
        return paramiko.OPEN_SUCCEEDED if kind == 'session' else paramiko.OPEN_FAILED_ADMINISTRATIVELY_PROHIBITED

class FileHandle(paramiko.SFTPHandle):
    def __init__(self, path, flags, remote_path):
        super().__init__(flags)
        self.remote_path = remote_path
        descriptor = os.open(path, flags, 0o600)
        mode = 'r+b' if flags & os.O_RDWR else 'wb' if flags & os.O_WRONLY else 'rb'
        self.file = os.fdopen(descriptor, mode)
        if not flags & os.O_WRONLY:
            self.readfile = self.file
        if flags & (os.O_WRONLY | os.O_RDWR):
            self.writefile = self.file
    def stat(self):
        failure = operation_status('fstat', self.remote_path)
        return failure if failure is not None else paramiko.SFTPAttributes.from_stat(os.fstat(self.file.fileno()))
    def read(self, offset, length):
        failure = operation_status('read', self.remote_path)
        return failure if failure is not None else super().read(offset, length)
    def write(self, offset, data):
        failure = operation_status('write', self.remote_path)
        return failure if failure is not None else super().write(offset, data)

class Files(paramiko.SFTPServerInterface):
    def canonicalize(self, path):
        # SFTP virtual root intentionally contains a symlink to test root checks.
        try:
            return '/' + str((root / path.lstrip('/')).resolve().relative_to(root))
        except (ValueError, OSError, RuntimeError):
            return '/outside-fixture'
    def local(self, path, *, follow_link=True):
        # Keep the requested suffix: POSIX lstat('link/') follows a directory
        # link, unlike lstat('link'). pathlib alone would silently erase it.
        raw_path = os.path.join(str(root), path.lstrip('/'))
        candidate = Path(raw_path)
        if follow_link or candidate == root or path.split('/')[-1] in ('', '.', '..'):
            resolved = candidate.resolve()
        else:
            # LSTAT/READLINK/REMOVE must inspect the link itself, including a
            # dangling, cyclic or outside-pointing link. Its parent must still
            # resolve inside the fixture. Normalize a final '..' lexically so
            # it cannot bypass this check without following the final link.
            resolved = Path(os.path.normpath(candidate.parent.resolve() / candidate.name))
        if not resolved.is_relative_to(root):
            raise PermissionError('outside fixture')
        return raw_path
    @staticmethod
    def failure(error):
        # pathlib raises RuntimeError for symlink loops on Python <= 3.12.
        # Return an SFTP failure instead of dropping the client's session.
        code = errno.ELOOP if isinstance(error, RuntimeError) else error.errno
        return paramiko.SFTPServer.convert_errno(code or errno.EACCES)
    def list_folder(self, path):
        failure = operation_status('list_folder', path)
        if failure is not None: return failure
        try:
            rows = []
            for item in Path(self.local(path)).iterdir():
                row = paramiko.SFTPAttributes.from_stat(item.lstat())
                attrs = faults.get('readdir_attrs', {}).get(posixpath.join(path, item.name), {})
                for field, value in attrs.items():
                    setattr(row, {'mode': 'st_mode', 'size': 'st_size'}[field], value)
                row.filename = item.name
                rows.append(row)
            for name in faults.get('readdir_extra', {}).get(path, []):
                row = paramiko.SFTPAttributes()
                row.st_mode = stat.S_IFREG | 0o644
                row.st_size = 0
                row.filename = name
                rows.append(row)
            return rows
        except (OSError, RuntimeError) as error:
            return self.failure(error)
    def stat(self, path):
        failure = operation_status('stat', path)
        if failure is not None: return failure
        try: return paramiko.SFTPAttributes.from_stat(os.stat(self.local(path)))
        except (OSError, RuntimeError) as error: return self.failure(error)
    def lstat(self, path):
        failure = operation_status('lstat', path)
        if failure is not None: return failure
        try: return paramiko.SFTPAttributes.from_stat(os.lstat(self.local(path, follow_link=False)))
        except (OSError, RuntimeError) as error: return self.failure(error)
    def readlink(self, path):
        failure = operation_status('readlink', path)
        if failure is not None: return failure
        try: return os.readlink(self.local(path, follow_link=False))
        except (OSError, RuntimeError) as error: return self.failure(error)
    def remove(self, path):
        if not allow_remove: return paramiko.SFTP_PERMISSION_DENIED
        failure = operation_status('remove', path)
        if failure is not None: return failure
        try:
            os.unlink(self.local(path, follow_link=False))
            return paramiko.SFTP_OK
        except (OSError, RuntimeError) as error: return self.failure(error)
    def rmdir(self, path):
        if not allow_remove: return paramiko.SFTP_PERMISSION_DENIED
        failure = operation_status('rmdir', path)
        if failure is not None: return failure
        try:
            os.rmdir(self.local(path, follow_link=False))
            return paramiko.SFTP_OK
        except (OSError, RuntimeError) as error: return self.failure(error)
    def mkdir(self, path, attr):
        if not allow_write: return paramiko.SFTP_PERMISSION_DENIED
        failure = operation_status('mkdir', path)
        if failure is not None: return failure
        try:
            os.mkdir(self.local(path, follow_link=False), attr.st_mode or 0o755)
            return paramiko.SFTP_OK
        except (OSError, RuntimeError) as error: return self.failure(error)
    def open(self, path, flags, attr):
        if flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC | os.O_APPEND) and not allow_write:
            return paramiko.SFTP_PERMISSION_DENIED
        failure = operation_status('open', path)
        if failure is not None: return failure
        try: return FileHandle(self.local(path), flags, path)
        except (OSError, RuntimeError) as error: return self.failure(error)

connections = []
def serve(client):
    transport = paramiko.Transport(client)
    connections.append(transport)
    transport.add_server_key(key)
    transport.set_subsystem_handler('sftp', paramiko.SFTPServer, Files)
    try:
        transport.start_server(server=Auth())
        while transport.is_active(): threading.Event().wait(0.1)
    except (EOFError, OSError, paramiko.SSHException): pass
    finally: transport.close()

fingerprint = 'SHA256:' + base64.b64encode(hashlib.sha256(key.asbytes()).digest()).decode().rstrip('=')
print(json.dumps({'port': listener.getsockname()[1], 'hostKey': fingerprint}), flush=True)
while True:
    client, _ = listener.accept()
    threading.Thread(target=serve, args=(client,), daemon=True).start()

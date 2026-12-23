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
parser.add_argument('--audit-jsonl')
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
                         'fstat', 'read', 'write', 'remove', 'rmdir', 'mkdir',
                         'close', 'readdir'):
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
for path, attrs in faults.get('fstat_attrs', {}).items():
    if not isinstance(attrs, dict) or set(attrs) - {'mode', 'size'}:
        parser.error('fstat_attrs entries must contain mode and/or size')
    if any(value is not None and type(value) is not int for value in attrs.values()):
        parser.error('fstat_attrs values must be integers or null')

audit_lock = threading.Lock()
audit_count = 0
audit_file = open(options.audit_jsonl, 'a', buffering=1) if options.audit_jsonl else None
def audit(operation, path='', **details):
    global audit_count
    if audit_file is None: return
    with audit_lock:
        if audit_count >= 10000: return
        audit_count += 1
        audit_file.write(json.dumps({'operation': operation, 'path': path, **details}) + '\n')
        audit_file.flush()

closed_channels = set()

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
    # ssh-keygen's default format; dartssh2 rejects a passphrase given for it
    # when unencrypted, so this covers the empty-passphrase path.
    from cryptography.hazmat.primitives import serialization
    (root / 'fixture-key-openssh').write_bytes(client_key.key.private_bytes(
        serialization.Encoding.PEM,
        serialization.PrivateFormat.OpenSSH,
        serialization.NoEncryption(),
    ))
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
    def check_channel_subsystem_request(self, channel, name):
        if name == 'sftp':
            if faults.get('close_subsystem_request'):
                channel.close()
                return False
            if faults.get('reject_subsystem'):
                return False
        return super().check_channel_subsystem_request(channel, name)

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
        audit('open', remote_path, handle=id(self))
    def stat(self):
        audit('fstat', self.remote_path, handle=id(self))
        failure = operation_status('fstat', self.remote_path)
        if failure is not None: return failure
        attrs = paramiko.SFTPAttributes.from_stat(os.fstat(self.file.fileno()))
        for field, value in faults.get('fstat_attrs', {}).get(self.remote_path, {}).items():
            setattr(attrs, {'mode': 'st_mode', 'size': 'st_size'}[field], value)
        return attrs
    def read(self, offset, length):
        audit('read', self.remote_path, handle=id(self), offset=offset, length=length)
        failure = operation_status('read', self.remote_path)
        return failure if failure is not None else super().read(offset, length)
    def write(self, offset, data):
        audit('write', self.remote_path, handle=id(self), offset=offset, length=len(data))
        failure = operation_status('write', self.remote_path)
        return failure if failure is not None else super().write(offset, data)
    def close(self):
        if not self.file.closed:
            audit('close', self.remote_path, handle=id(self))
        return super().close()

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

class AuditedSftpServer(paramiko.SFTPServer):
    def _open_folder(self, request_number, path):
        before = set(self.folder_table)
        super()._open_folder(request_number, path)
        for name in set(self.folder_table) - before:
            folder = self.folder_table[name]
            folder.remote_path = path
            audit('opendir', path, handle=id(folder))

    def _read_folder(self, request_number, folder):
        path = folder.remote_path
        audit('readdir', path, handle=id(folder))
        failure = operation_status('readdir', path)
        if failure is not None:
            self._send_status(request_number, failure)
            return
        super()._read_folder(request_number, folder)

    def _process(self, command, request_number, msg):
        from paramiko.sftp import CMD_CLOSE, CMD_LSTAT, CMD_STAT
        if command == CMD_CLOSE:
            name = msg.get_binary()
            folder = self.folder_table.pop(name, None)
            handle = folder if folder is not None else self.file_table.pop(name, None)
            if handle is None:
                self._send_status(request_number, paramiko.SFTP_BAD_MESSAGE)
                return
            path = handle.remote_path
            if folder is not None:
                audit('closedir', path, handle=id(handle))
            handle.close()
            failure = operation_status('close', path)
            self._send_status(request_number, paramiko.SFTP_OK if failure is None else failure)
            return

        # A one-shot subsystem close leaves the SSH transport alive. It models
        # servers restarting just their SFTP service, without timing sleeps.
        operation = {CMD_LSTAT: 'lstat', CMD_STAT: 'stat'}.get(command)
        path = paramiko.Message(msg.get_remainder()).get_text() if operation else None
        super()._process(command, request_number, msg)
        if operation and faults.get('close_channel_after', {}).get(operation) == path:
            with audit_lock:
                key = (operation, path)
                first = key not in closed_channels
                closed_channels.add(key)
            if first:
                audit('channel-close', path)
                self.sock.close()

connections = []
def serve(client):
    transport = paramiko.Transport(client)
    audit('connect', session=id(transport))
    connections.append(transport)
    transport.add_server_key(key)
    transport.set_subsystem_handler('sftp', AuditedSftpServer, Files)
    try:
        transport.start_server(server=Auth())
        while transport.is_active(): threading.Event().wait(0.1)
    except (EOFError, OSError, paramiko.SSHException): pass
    finally:
        transport.close()
        audit('disconnect', session=id(transport))

fingerprint = 'SHA256:' + base64.b64encode(hashlib.sha256(key.asbytes()).digest()).decode().rstrip('=')
print(json.dumps({'port': listener.getsockname()[1], 'hostKey': fingerprint}), flush=True)
while True:
    client, _ = listener.accept()
    threading.Thread(target=serve, args=(client,), daemon=True).start()

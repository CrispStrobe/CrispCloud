"""Isolated SFTP fixture; read-only unless --allow-remove is explicitly set.

Requires paramiko; never uses OS accounts. Even in removal mode, writes,
uploads and paths whose parents escape the fixture remain forbidden.
"""
import base64
import errno
import hashlib
import json
import os
from pathlib import Path
import socket
import sys
import threading
import paramiko

root = Path(sys.argv[1]).resolve()
auth_mode = sys.argv[2] if len(sys.argv) > 2 else 'password'
allow_remove = '--allow-remove' in sys.argv[3:]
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

class ReadHandle(paramiko.SFTPHandle):
    def __init__(self, path):
        super().__init__()
        self.readfile = open(path, 'rb')
    def stat(self):
        return paramiko.SFTPAttributes.from_stat(os.fstat(self.readfile.fileno()))

class Files(paramiko.SFTPServerInterface):
    def canonicalize(self, path):
        # SFTP virtual root intentionally contains a symlink to test root checks.
        try:
            return '/' + str((root / path.lstrip('/')).resolve().relative_to(root))
        except (ValueError, OSError, RuntimeError):
            return '/outside-fixture'
    def local(self, path, *, follow_link=True):
        candidate = root / path.lstrip('/')
        if follow_link or candidate == root:
            resolved = candidate.resolve()
        else:
            # LSTAT/READLINK/REMOVE must inspect the link itself, including a
            # dangling, cyclic or outside-pointing link. Its parent must still
            # resolve inside the fixture. Normalize a final '..' lexically so
            # it cannot bypass this check without following the final link.
            resolved = Path(os.path.normpath(candidate.parent.resolve() / candidate.name))
        if not resolved.is_relative_to(root):
            raise PermissionError('outside fixture')
        return candidate
    @staticmethod
    def failure(error):
        # pathlib raises RuntimeError for symlink loops on Python <= 3.12.
        # Return an SFTP failure instead of dropping the client's session.
        code = errno.ELOOP if isinstance(error, RuntimeError) else error.errno
        return paramiko.SFTPServer.convert_errno(code or errno.EACCES)
    def list_folder(self, path):
        try:
            rows = []
            for item in self.local(path).iterdir():
                row = paramiko.SFTPAttributes.from_stat(item.lstat())
                row.filename = item.name
                rows.append(row)
            return rows
        except (OSError, RuntimeError) as error:
            return self.failure(error)
    def stat(self, path):
        try: return paramiko.SFTPAttributes.from_stat(self.local(path).stat())
        except (OSError, RuntimeError) as error: return self.failure(error)
    def lstat(self, path):
        try: return paramiko.SFTPAttributes.from_stat(self.local(path, follow_link=False).lstat())
        except (OSError, RuntimeError) as error: return self.failure(error)
    def readlink(self, path):
        try: return os.readlink(self.local(path, follow_link=False))
        except (OSError, RuntimeError) as error: return self.failure(error)
    def remove(self, path):
        if not allow_remove: return paramiko.SFTP_PERMISSION_DENIED
        try:
            self.local(path, follow_link=False).unlink()
            return paramiko.SFTP_OK
        except (OSError, RuntimeError) as error: return self.failure(error)
    def rmdir(self, path):
        if not allow_remove: return paramiko.SFTP_PERMISSION_DENIED
        try:
            self.local(path, follow_link=False).rmdir()
            return paramiko.SFTP_OK
        except (OSError, RuntimeError) as error: return self.failure(error)
    def open(self, path, flags, attr):
        if flags & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC): return paramiko.SFTP_PERMISSION_DENIED
        try: return ReadHandle(self.local(path))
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

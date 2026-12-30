# Google Drive and OneDrive in the CLI

Implemented for [#308](https://github.com/CrispStrobe/CrispCloud/issues/308).
The CLI uses `packages/crisp_oauth`, a pure Dart HTTP/OAuth package. Provider
endpoints, Graph path addressing, Google query escaping and the existing Google
name codec are shared with the GUI. GUI credential storage and platform login
integration remain in the GUI; CLI credentials are separate.

## Register a client first

There is no bundled client ID, borrowed application identity, or client-ID-free
login. A client ID identifies a registered application, not your Microsoft or
Google email address. Browser consent cannot replace this registration.

The [28 December report](https://github.com/CrispStrobe/CrispCloud/issues/1#issuecomment-8165796173)
says Google worked in 1.3.13 but the reporter could not obtain a OneDrive client
ID in Azure. That is an onboarding prerequisite, not evidence that a different
OAuth flow bypasses registration. If app registration is unavailable, ask the
Microsoft Entra tenant administrator to register/approve the desktop app and
provide its **Application (client) ID**. No shared application ID has been
invented or added by this implementation.

### Google Drive

1. In a Google Cloud project, enable the Drive API and configure the OAuth consent
   screen. Add your account as a test user while the app is in testing.
2. Create an OAuth client of type **Desktop app**. Use its client ID below.
3. If Google requires the desktop client's issued client secret, supply it via
   the `CRISP_GOOGLE_CLIENT_SECRET` environment variable (or select another
   variable with `--client-secret-env`). Do not pass it on the command line.
   This issued desktop value is not a confidential-server authentication boundary.
4. Connect and approve access in your system browser:

   ```sh
   crispcloud connect gdrive YOUR_DESKTOP_CLIENT_ID --name drive --default
   crispcloud ls --provider drive /
   ```

The scope is `https://www.googleapis.com/auth/drive`: browsing and changing
arbitrary existing files needs access beyond app-created files. Consent/testing
limits and refresh-token expiration are controlled by Google. `google-drive` is
an alias for `gdrive`.

### Microsoft OneDrive

1. Register an app in Microsoft Entra. Choose supported account types appropriate
   to the account, including personal Microsoft accounts if needed.
2. Add **Mobile and desktop applications** with redirect URI
   `http://localhost/callback`. The CLI uses a random available loopback port;
   Microsoft ignores the port when matching localhost native redirects. This
   registration is separate from the GUI's existing fixed-port redirect.
3. Use delegated `Files.ReadWrite` and `offline_access` permissions. Configure the
   registration for a public desktop client. No Microsoft client secret is used.
   Tenant consent policy can still require administrator approval.
4. Connect using the Application (client) ID:

   ```sh
   crispcloud connect onedrive YOUR_APPLICATION_CLIENT_ID --name msdrive
   crispcloud ls --provider msdrive /
   ```

The adapter addresses the signed-in user's default drive through `/me/drive`.
It does not select SharePoint sites, other users' drives, or national-cloud
endpoints. A personal Microsoft account still needs access to a valid app
registration; creating a personal account does not guarantee portal access.

## Browser and unattended use

`connect` listens only on IPv4 loopback, uses a fresh random OAuth state and
PKCE S256 verifier, and checks callback method, host, path and state. It times
out after three minutes and closes the listener after success or failure.
`--no-browser` prints the URL without launching a browser; open it on the same
computer. This is not a remote-host/device-code or deprecated copy/paste-code
flow. Regular file commands never start an interactive login: they refresh saved
tokens or ask you to reconnect.

Tokens are stored in randomly named files in `oauth/` beside the selected CLI
config. The token path must be absolute and point to a JSON file in a directory
named `oauth`. The YAML contains only `type`, `client_id`, `token_file`, and (Google)
the environment-variable name. Tokens are bound to provider and client ID.
Directories/files are restricted to 0700/0600 on POSIX; Windows uses an explicit
current-user ACL. Writes use a private staging directory and atomic rename;
a file lock serializes refresh rotation between CLI processes. Failure to
restrict or persist credentials fails the operation. These files are **not
encrypted at rest**: use a private OS account and disk encryption. Keep the
Google secret environment variable available for unattended refreshes.

Reconnecting creates a fresh token file and replaces that alias only after
login and a successful listing. Previous token files are deliberately retained
for recovery; remove obsolete files explicitly when no process uses them.
To revoke access, remove the app grant in Google/Microsoft account settings,
then remove its CLI configuration and token file. Tokens and provider response
bodies are not included in CLI error messages or `providers --json` output.

## Operations and boundaries

- Listing/stat use pagination. Only an actual not-found response becomes absent;
  incomplete Google searches and duplicate listing paths stop the operation.
  Permission, quota, throttling and authentication failures remain errors.
- Google paths resolve by parent ID; duplicate names fail as ambiguous instead
  of selecting an arbitrary item. The GUI's full-width slash/backslash mapping
  is retained. Google native documents require an explicit export in the GUI.
- Uploads overwrite an existing file at the requested path and reject folders.
  Non-empty uploads use resumable sessions with 10 MiB chunks; Google and Graph
  acknowledgements must match the next offset. Empty files are supported.
  A network interruption is reported without replaying an uncertain mutation;
  inspect the destination before retrying. Sessions are not resumed across CLI
  invocations and unused sessions expire at the provider.
- File downloads stream to a temporary file beside the destination, then rename
  after success. Both download modes check the received length against HTTP
  and provider metadata when available. Without either length, a clean early
  EOF cannot be detected. The byte-array API defaults to 64 MiB. Consumers
  such as the CLI PDF reader can supply a tighter limit before buffering. Preauthenticated
  Microsoft transfer URLs receive no OAuth bearer header. API pagination and
  transfer URL hosts are checked, and redirects never forward bearer tokens.
- Directory creation includes parents. Move/rename rejects an already observed
  destination and rejects root/self-descendant moves. Google Drive permits
  duplicate names, so this is not an atomic no-clobber guarantee under concurrent
  remote writers. Deletes send items to provider trash/recycle bin.
- Expiring anonymous share links are explicitly unsupported: these accounts
  cannot uniformly guarantee the CLI's expiration contract. No public permission
  is silently created.

## Validation

```sh
cd packages/crisp_oauth
dart pub get
dart analyze
dart test test ../../cli/test/oauth_drive_adapter_test.dart
# From the repository root, with the existing CLI dependencies available:
cd cli
dart pub get
dart test test/oauth_drive_adapter_test.dart test/oauth_factory_test.dart
```

HTTP fixtures cover OAuth callbacks, token refresh/rotation, pagination, path
resolution, file operations and error handling without live credentials. Local
fixtures do not establish live-account, Windows ACL, signed-binary or release
acceptance. Perform disposable-account acceptance on both providers before
shipping. The focused CI job uses one Linux Dart runner, no cloud credentials,
Flutter installation, native build or provider matrix.

References: [Google desktop OAuth](https://developers.google.com/identity/protocols/oauth2/native-app),
[Microsoft redirect restrictions](https://learn.microsoft.com/en-us/entra/identity-platform/reply-url),
[Graph upload sessions](https://learn.microsoft.com/en-us/graph/api/driveitem-createuploadsession),
[Drive resumable uploads](https://developers.google.com/workspace/drive/api/guides/manage-uploads).

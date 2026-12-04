# Crisp Link Safety

A dependency-free Dart library for checking web links before opening them from a message or document. It runs locally on Dart VM and Flutter web. Checks do not contact the link destination, resolve redirects or send URLs to a reputation service. The native CLI uses the same checker.

## Use the library

```dart
import 'package:crisp_link_safety/crisp_link_safety.dart';
import 'package:crisp_link_safety/crisp_link_safety_starter.dart';

final starter = bundledLinkSafetyDataset(DateTime.now());
final checker = LinkSafetyChecker(datasets: [if (starter != null) starter]);
final result = checker.check(
  'https://portal.example/statement',
  displayedText: 'https://bank.example/',
);
// result.verdict == LinkVerdict.suspicious
// result.reasons.single.code == 'displayedHostMismatch'
```

Pass the original destination and visible anchor text before launching. A non-null `result.uri` contains the exact URI the checker assessed. Use that URI for navigation after applying the host's warning and confirmation policy. Use `uri.host` when showing the destination. `result.toJson()` omits credentials, paths, queries, fragments and the original label.

| Verdict | Meaning |
| --- | --- |
| `noKnownIndicators` | The enabled checks found no reason to warn. Newly created threats, redirects and unlisted sites can pass. |
| `suspicious` | A URL-shaped label names a different host, the destination embeds credentials, uses a numeric address or has an internationalized host whose spelling needs review. |
| `knownThreat` | At least one loaded list matches. Each matching reason names its source. |
| `blocked` | The input is outside the supported web-link syntax, contains ambiguous authority syntax, backslashes, or invisible formatting controls. The launch URI is absent. |

Local rules work without datasets. The bundled starter is a small CC0 sample of PhishDestroy's primary DNS-active domain list. It matches exact hosts for seven days from the source snapshot and is inactive outside that window. The source revision and timestamp are in `lib/crisp_link_safety_starter.dart`. A new app release can refresh the starter. The apps' download managers can install larger, current lists independently. Hosts must remove inactive lists when constructing the checker.

`ThreatDataset.domains` accepts ASCII DNS entries including IDNA A-labels and normalizes case and a final root dot. Descendants match only with explicit `includeSubdomains: true` and on a DNS label boundary. `ThreatDataset.urls` preserves scheme, non-default port, path, query and any listed fragment. A fragmentless entry also covers a fragment reference to the same page. The index uses Dart URI normalization and treats an empty HTTP path as `/`. A listed page on a shared host does not flag other pages. Internationalized hosts require review in Unicode, percent-encoded UTF-8 or ASCII A-label form. This package does not implement UTS #46 conversion between them. There is no brand-name, lookalike or content classifier.

The checker accepts absolute HTTP and HTTPS addresses. Applications can handle internal document anchors and supported mail actions in their own typed navigation paths.

## Use the CLI

From the package directory:

```sh
dart run bin/crisp_link_safety.dart --json --displayed https://bank.example/ https://portal.example/statement
dart run bin/crisp_link_safety.dart --dataset hosts.json --json -
```

A single dash reads one destination from standard input. The CLI accepts repeatable local JSON lists with `--dataset`. Explicit lists supply the complete dataset selection. Without an explicit list the CLI uses the bundled starter while current. Local rules always run. For a standalone binary, run `dart compile exe bin/crisp_link_safety.dart -o crisp-link-check`.

Example `hosts.json` with a reserved demonstration host:

```json
{
  "schemaVersion": 1,
  "type": "domains",
  "source": "Local example",
  "includeSubdomains": false,
  "entries": ["listed.example"]
}
```

For individual pages, use `"type": "urls"`, supply full HTTP(S) URLs, and omit `includeSubdomains`. The CLI rejects malformed data and caps each input list at 32 MiB. Explicit files are operator-managed and carry no automatic expiry. Supply only current lists whose terms permit the intended use.

| Exit status | Result |
| --- | --- |
| 0 | No known indicators, or help displayed |
| 1 | Suspicious |
| 2 | Known threat |
| 3 | Blocked |
| 64 | Invalid invocation or unreadable / invalid dataset |

## License

The Dart code is MIT licensed. The bundled sample uses PhishDestroy's CC0 primary dataset. Source information and the generator are distributed with the package.

# Link safety packages

The canonical Dart checker and CLI and their Flutter integration are maintained
in [CrispOffice at the integrated source revision](https://github.com/CrispStrobe/CrispOffice/tree/1c5cef5e2d93f958d16eb7263faecacd787a9cdf/packages).
CrispCloud vendors the complete packages so normal builds use fixed local paths.

| Directory under packages/ | Git tree at the source revision |
| --- | --- |
| crisp_link_safety | 7467dcc8d5f85125c145b58c7677f2e086c23666 |
| crisp_link_safety_flutter | 18716b5d99d7c860d652f34afd82a4c24cbf75c6 |

For an update, copy both package directories from the same reviewed supplier
revision and update this record. Exclude generated build and dependency caches.
Compare the committed trees in each repository with
`git rev-parse HEAD:packages/crisp_link_safety HEAD:packages/crisp_link_safety_flutter`.
Run the checker tests, Flutter warning/download tests and Cloud mail-preview
tests after changing the integration. Dataset sources, terms, refresh
intervals and the starter regeneration procedure live with the packages.

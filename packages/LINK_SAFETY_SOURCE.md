# Link safety packages

The canonical Dart checker and CLI and their Flutter integration are maintained
in [CrispOffice at the integrated source revision](https://github.com/CrispStrobe/CrispOffice/tree/07c7850bc5f1cc1a1e933f9885cbe8bec5181551/packages).
CrispCloud vendors the complete packages so normal builds use fixed local paths.

| Directory under packages/ | Git tree at the source revision |
| --- | --- |
| crisp_link_safety | 252c78796b601e68322760f3a89f73db3f9ad7f2 |
| crisp_link_safety_flutter | 09a4319711d61c55baa05c3c14cfb25b690b6a43 |

For an update, copy both package directories from the same reviewed supplier
revision and update this record. Exclude generated build and dependency caches.
Compare the committed trees in each repository with
`git rev-parse HEAD:packages/crisp_link_safety HEAD:packages/crisp_link_safety_flutter`.
Run the checker tests, Flutter warning/download tests and Cloud mail-preview
tests after changing the integration. Dataset sources, terms, refresh
intervals and the starter regeneration procedure live with the packages.

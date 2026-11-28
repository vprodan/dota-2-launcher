# Security

Please report security problems privately, through GitHub's "Report a vulnerability" (the repository's
Security tab), not in a public issue.

What the app does, for judging a report: it is ad hoc signed and not notarized; it uses no network at run time
(the ValveResourceFormat CLI it bundles runs in a sandbox without network access); it writes only to its data
folder (or, when that folder's path is too long, a private folder of yours under /private/tmp), its preferences
(`~/Library/Preferences`), Apple's Metal cache folder for Dota and the game's pipeline cache file;
`--prepare` and `--plan` also use a temporary folder; `--derive`, `--diff`, `--delta-run` and `--tier-run` write only
to the paths you give them. It starts the game through Steam and loads nothing into it.

# development

The `development` plugin marketplace of itemis AG for [Claude Code](https://claude.com/product/claude-code):
plugins for developers. Its sibling, the
[`common`](https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/common)
marketplace, holds the plugins for every itemis affiliate, developer or not;
some plugins of this marketplace depend on plugins of that one.

## Installation

Both marketplaces are part of itemis' Claude Team plan, where their plugins can
be installed without further setup. To add this one by hand, add `common` as
well, because plugins of this marketplace depend on plugins of that one:

```shell
/plugin marketplace add https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/common.git
/plugin marketplace add https://gitlab.com/itemis/itemis-ai/plugin-marketplaces/development.git
```

Then install a plugin with `/plugin install <plugin>@development`. The plugins
live under [`plugins/`](plugins/), each with a README that lists its skills,
and [`.claude-plugin/marketplace.json`](.claude-plugin/marketplace.json) lists
them all.

## Where the plugins come from

Plugins are either delivered or added here by hand:

- **Delivered plugins** are written in another repository and committed here by
  [skillship](https://github.com/stephaneberle9/skillship), a tool that delivers
  a selection of skills with their dependencies to a target repository. The file
  `.skillship.json` at the root records which files a delivery owns. Change such
  a file in its source repository, not here: the next delivery stops when a
  delivered file was edited in this repository, and offers the edit as a patch
  for the source. The source of the current delivery is
  [dev-catalysts](https://github.com/stephaneberle9/dev-catalysts).
- **Plugins added by hand** live beside them under `plugins/`, with an entry of
  their own in `.claude-plugin/marketplace.json`. A delivery changes only the
  entries of the plugins it delivers and writes no other plugin's files.

## Earlier content

The branch `backup-main` holds this repository as it was before the first
delivery, including the plugins `git` and `review`. What becomes of them is
tracked in the issues of this repository.

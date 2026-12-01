# Quicklinks

Quicklinks lists the bookmarks and site searches saved in Settings ▸ Extensions ▸ Quicklinks. The lists live under `extensions.links-search` in `config.json`.

Type a saved title or keyword at the root, or type `links` to browse and filter your list. For a search link, type the keyword and query together, or select the link and enter a query when prompted. Settings validates the URL on save and focuses the URL field if it needs correction. A bookmark hotkey opens the link directly. A search hotkey opens at the query prompt.

New entries start with a globe. Opening a web bookmark or submitting a site search lets Quicklinks fetch its site's favicon in the background. The same cached image serves bookmarks and searches on that site. On a submitted run, Quicklinks also reuses any existing site icons for the other saved entries without contacting their sites. The icons appear in root results and the Quicklinks list.

The Quicklinks recipe in `extension-contract.md` in Wicket’s working folder shows the file format and a hotkey binding.

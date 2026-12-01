# Quicklinks

Quicklinks lists the bookmarks and site searches saved in Settings ▸ Extensions ▸ Quicklinks. The lists live under `extensions.links-search` in `config.json`.

Type a saved title or keyword at the root, or type `links` to browse and filter your list. For a search link, type the keyword and query together, or select the link and enter a query when prompted. Settings validates the URL on save and focuses the URL field if it needs correction. A bookmark hotkey opens the link directly. A search hotkey opens at the query prompt.

Opening a bookmark or submitting a site search starts a background favicon lookup for its site. Once cached, the favicon appears in the root results and Quicklinks list. Rows without a cached favicon show a globe. Quicklinks stores PNGs in `WICKET_DATA_DIR` keyed by the SHA-256 of the normalized site root URL.

The Quicklinks recipe in `extension-contract.md` in Wicket’s working folder shows the file format and a hotkey binding.

# Quicklinks

Quicklinks lists the bookmarks and site searches saved in Settings ▸ Extensions ▸ Quicklinks. The lists live under `extensions.links-search` in `config.json`.

Type a saved title or keyword at the root, or type `links` to browse and filter your list. For a search link, type the keyword and query together, or select the link and enter a query when prompted. Settings validates the URL on save and focuses the URL field if it needs correction. A bookmark hotkey opens the link directly. A search hotkey opens at the query prompt.

New entries start with a globe. Opening a web bookmark or submitting a site search lets Quicklinks fetch its site's favicon in the background. The same cached image serves bookmarks and searches on that site. On a submitted run, Quicklinks also reuses any existing site icons for the other saved entries without contacting their sites. The icons appear in root results and the Quicklinks list.

## Config and headless use

Add entries to the two lists under `extensions.links-search` in `config.json`, preserving existing entries and hotkeys.

```json
{"extensions":{"links-search":{
  "links":[{"id":"my-docs","title":"My docs","url":"https://example.com/docs"}],
  "searches":[{"id":"youtube","title":"Search YouTube","keyword":"yt","url":"https://www.youtube.com/results?search_query={query}"}]
}},"hotkeys":[{"keys":"ctrl+option+y","address":"wicket://links-search?entry=searches/youtube"}]}
```

Bookmarks need a complete URL and can have a keyword. Site searches need a keyword and an HTTP(S) template with a fixed host and `{query}` in a path segment or query value. Quicklinks encodes the query before opening the URL. Bind a bookmark with `wicket://links-search?entry=links/<id>`.

Run `Wicket --extension links-search --input TEXT` to filter indexed entries. To open a URL or run a fixed search, use a submitted `open-link` action with `fields.template`, optional `fields.query`, and optional `fields.bundleID` for the browser. The same action can be called from a custom item's `run` action.

```sh
Wicket --extension links-search --submitted --action open-link --fields '{"template":"https://www.youtube.com/results?search_query={query}","query":"cats"}'
```

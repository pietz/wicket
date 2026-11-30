# Glass Lab

A throwaway window with Wicket's panel (pill, list, canvas) for judging surface looks by eye, live, over real wallpapers. Not part of the app or `Scripts/check.sh`.

```sh
cd tools/glass-lab && swift run
```

↑/↓ switch look · ←/→ Tint (0–85%) · ⇧←/→ Blur (0–3×) · ⌘D light/dark/system · ⌘J join pill and card · drag to move · ⌘Q quit.

Add a look by appending to `looks` in `main.swift`. The "Glass" look uses Wicket's [GlassSurface](../../Sources/WicketApp/GlassSurface.swift).

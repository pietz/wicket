(() => {
  const theme = document.querySelector(".theme");
  const root = document.documentElement;
  const dark = matchMedia("(prefers-color-scheme: dark)");
  const look = () => root.dataset.theme || (dark.matches ? "dark" : "light");
  const syncTheme = () => theme.setAttribute("aria-checked", String(look() === "dark"));
  syncTheme();
  theme.hidden = false;
  dark.addEventListener("change", syncTheme);
  theme.addEventListener("click", () => {
    const next = look() === "dark" ? "light" : "dark";
    root.dataset.theme = next;
    for (const meta of document.querySelectorAll('meta[name="theme-color"]')) {
      meta.content = next === "dark" ? "#0c0e13" : "#fbfbfd";
    }
    syncTheme();
  });

  // The newest release, when GitHub answers; the page already links a known one.
  fetch("https://api.github.com/repos/pietz/wicket/releases?per_page=1")
    .then((response) => (response.ok ? response.json() : []))
    .then(([release]) => {
      const dmg = release?.assets?.find((asset) => asset.name.endsWith(".dmg"));
      if (!dmg) return;
      for (const link of document.querySelectorAll("[data-dl]")) link.href = dmg.browser_download_url;
      const version = release.tag_name.replace(/^v/, "") + (release.prerelease ? " beta" : "");
      for (const node of document.querySelectorAll("[data-version]")) node.textContent = version;
      const size = (dmg.size / 1e6).toFixed(1) + " MB";
      for (const node of document.querySelectorAll("[data-size]")) node.textContent = size;
    })
    .catch(() => {});
})();

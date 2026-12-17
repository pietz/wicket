# Convert

Convert (`units`) answers single quantities inline at the launcher. It supports length, mass, volume (US gallons), speed, duration, and temperature. Use `in` or `to` with a target in the same dimension, as in `10 km in mi`. Unit conversions work offline. In locales that group digits with whitespace, ASCII space, nonbreaking space, and narrow nonbreaking space all work as grouping marks.

For durations, use milliseconds (`ms`), seconds (`s`), minutes (`min`), or hours (`h`). For example, `90 min in hours` gives `1.5 hours`, `2 hours to minutes` gives `120 minutes`, and `1500 ms to s` gives `1.5 s`. Convert also accepts `sec`, `secs`, `mins`, `hr` and `hrs`. The abbreviation `m` means metres.

Currency input accepts case-insensitive ISO 4217 codes and prefix or suffix symbols, such as `€50 to gbp` or `50€ to gbp`. Convert caches [Frankfurter](https://frankfurter.dev/) reference rates for six hours per currency pair. If a refresh fails, the last known rate appears with a **Cached rate** label. Only the currency codes go to Frankfurter. For different currencies, the answer also shows the approximate rate per unit of the source currency when space permits. The rate uses up to six decimal places and is omitted if it would round to zero. Converting to the same currency needs no lookup.

In Settings ▸ Extensions ▸ Convert:

- **Home currency** (`homeCurrency`, default `USD`) supplies an omitted target and disambiguates `$` and `¥`.
- **Decimal places** (`decimals`, default `2`) offers 0–5. For example, `10 km to mi` gives `6.21 mi` at the default and `6.2137 mi` at 4. The result drops trailing zeros and uses your decimal separator.
- **Include unit when copying** (`includeUnit`, default `false`) adds the unit or currency code to the number copied on Return. Copied numbers omit grouping separators.

For headless use, run `Wicket --extension units --input '10 km in mi'`. Read the formatted result from the first item's `title` or its copy action for the clipboard value.

Agreed next work includes same-dimension addition and subtraction, and scalar multiplication and division.

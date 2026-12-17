# Calculator

## 1. Summary

Calculator evaluates dimensionless arithmetic inline as you type in Wicket. Return copies the result. It runs locally with no network or macOS permissions. Use Convert for unit or currency expressions.

## 2. What exists today (Phase 1)

Calculator (`calculator`) uses Swift and Darwin with no Foundation dependency. Its manifest declares contract 3 and the `equal` icon.

- **Root & grammar.** Type arithmetic with a digit and an operator, or a percentage of a number such as `30% of 120` → `36`. Without `=`, the word `of` needs spaces on both sides and each operand must be a number. Locale grouping works on both sides, including `10% of 1,00,000` in India. Use a leading `=` for expressions such as `=10% of (200 + 50)` and the full grammar (`sqrt`, `abs`, `sin`, `cos`, `log` base-10, `round`, `mod(a; b)`, `pi`, `e`, scientific notation, `%`, `of`). Input is limited to 512 UTF-8 bytes and depth 64. The parser requires full consumption. Explicit quantity expressions show a hint pointing to Convert. For spoken math, use ⌘Return to ask the agent. Headless `Wicket --extension calculator --input TEXT` accepts the full grammar with an optional leading `=`.
- **Root screening:** Trims whitespace, normalizes Unicode operators (`−`, `×`, `÷`) and non-ASCII decimal digits, and rejects bare phone/date shapes (`555-1234`, `(555) 123-4567`, `+1 555-123-4567`, `2026-11-23`, `11/11/2026`, `11.11.2026`, `11-23-26`), while `555 - 1234` and `=555-1234` subtract. Partial bare inputs stay quiet; domain errors (`1/0`) show a status row; `=` adds input guidance (`Finish the expression`).
- **Exact decimal evaluator:** Checked `Int128` coefficients (signed scale, ties-to-even rounding) with `Double` fallback marked `≈`. Exact integers display and copy in full (`9007199254740992 + 1` → `9007199254740993`). The title uses the request’s decimal mark, grouping mark, and grouping widths. Input accepts the locale marks and pasted grouping spaces (ASCII space, NBSP, NNBSP).
- **Number settings.** In Settings ▸ Extensions ▸ Calculator, choose the input decimal mark with `inputFormat` (Locale by default, Dot, or Comma), the display style with `outputFormat` (Automatic by default, Fixed, or Scientific), and `precision` from 0 to 5. The default of 2 shows `1/3` as `≈ 0.33`. Automatic limits decimal places and omits trailing fractional zeros. Fixed always shows the chosen number of decimal places. Scientific counts significant digits, with a minimum of one.
- **Actions:** Prominent item `result` copies at shown precision with local decimal mark (no grouping or `≈`); ⌘K offers **Copy Machine Number** (uses an ASCII dot, offered when the decimal mark is different), **Paste Result**, and **Use Result** (`=` + ungrouped result at root).

## 3. Planned design (Phases 2–3)

### Modes and UX

The `calc` page returns as Programmer and date math ship. History joins that page in Phase 3.

| User action | Planned behavior |
| --- | --- |
| Opens `calc` and enters math | Canvas view with copy as default action; arrow keys reach modes and actions. |
| Enters date/clock math | `2026-11-23 + P14D` → `2026-12-07`, `09:30 + PT75M` → `10:45`, `2026-01-31 + P1M` → `2026-02-28`. Clock crossings show day offset; timestamps show zone/offset. Copy uses ISO date or 24-hour time (with offset). |
| Opens **Programmer** (`0xFF & 0x0F`) | Canvas shows hex first plus decimal, binary, octal. Starts hex, 32-bit, unsigned (per-visit canvas choices). Root `=0xFF & 0x0F` uses fixed defaults. Return copies active base. |
| Chooses **Explain This Result** | `agent` action drafts a question with expression, result, and mode. |
| Chooses **Save Calculation** / **History** | Explicitly saved records, newest first, with **Reuse Expression**, **Copy Saved Result**, and confirmed **Clear History**. |

References: [Spotlight](https://support.apple.com/guide/mac-help/get-calculations-and-conversions-in-spotlight-mchldd6ba066/mac) · [Alfred](https://www.alfredapp.com/help/features/calculator/) · [Raycast](https://manual.raycast.com/calculator).

### Technical details

- **Canvas views:** Use `body`, view-level actions, and named `run` actions with `fields.view` for Programmer and History, plus canvas choices for per-visit state.
- **Temporal math:** Typed ISO dates, 24-hour clocks, timestamps, ISO durations, `today`, and `now`. Gregorian civil math with month-end clamping for days/weeks/months/years; elapsed time for hours/minutes/seconds on timestamps. Use Darwin `timegm`, `mktime`, and `localtime_r`; round-trip local wall times and reject nonexistent/ambiguous DST times with an offset hint. Support `WICKET_CALCULATOR_TEST_CLOCK=<Unix seconds>@<IANA zone>` (setting `TZ` + `tzset()` inside the extension only) for deterministic tests.
- **Programmer:** `UInt64` masked to 8/16/32/64 bits; binary/octal/decimal/hex I/O; two's-complement signed decimal; `&`, `|`, `xor`, `~`, `<<`, `>>` (arithmetic/logical right shift; shift count < width). Reject out-of-range literals and overflow unless wrapped via `wrap(expression)` (labelled as wrapped).
- **Constants & History:** User constants would use list settings. History uses `WICKET_DATA_DIR`: only submitted **Save Calculation** writes (versioned file, atomic writes, ≤100 records, 30-day retention). `ans` reads the newest saved scalar.
- **Fast path:** Keep root arithmetic free of data reads and network access, holding the 30 ms root hold and **≤2 ms warm p95 regression** (`queryLatency` + `RecordingSurface`). A newly installed binary is to run once with an inert input (`0*0`) off the typing path.

## 4. Remaining phases

1. **Phase 2 — Canvas, Programmer, and v1 date math:** Per-visit defaults, radices/shifts/overflow, fixed-clock DST/leap/month-end tests, live Return, explanation draft, and measured explicit root date/clock dispatch.
2. **Phase 3 — Explicit history:** Save/reuse/retention/confirmed clear, storage isolation, concurrent writes; typing/Copy/Paste never mutate History.

## 5. Open question

What locale date/time format metadata should `ProviderRequest` carry for localized display after v1? Design together with Convert and Calendar once needed.

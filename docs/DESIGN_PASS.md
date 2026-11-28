# Crow design pass 3

Reviewed against the owner's device screenshots (Library, App page, Settings) and `docs/mockup/crow-ui-v3.png`.
I audited the screens without screenshots (Downloads, download bar, empty states, launch cover) in code.
Code: `LiveContainerSwiftUI/Crow/CrowTheme.swift` and `CrowViews.swift`.

## System rules (apply everywhere)

| Token | Value |
|---|---|
| Page title | `.largeTitle.bold()` on the top-level Library and Downloads pages, as native iOS does |
| Title | 24 bold, scaled with `@ScaledMetric(relativeTo: .title2)` (app name on the App page) |
| Section | 19 bold, scaled with `@ScaledMetric(relativeTo: .title3)` (`CrowSectionHeader`) |
| Card title | `.headline` (17 semibold) |
| Body | `.subheadline` (15) |
| Meta | `.footnote` (13). Status pills use `.caption` (12) medium. |
| Spacing | 8pt grid: 8, 16 and 24, with 4 and 12 for tight pairs. Page gutters 16. 24 between page blocks. 12 from section header to content and between cards. |
| Radii | Cards 14, buttons, fields and screenshots 10, icons 22% squircle. Only status pills are capsules. |
| Icons | 56 on Library cards, 72 on the App page, 40 in the download bar, 36 in lists |
| Tap targets | At least 44pt. Every icon-only button has a VoiceOver label. |
| Dynamic Type | Text styles or `@ScaledMetric` only, no fixed `.system(size:)` text. Bars use `minHeight`, never a fixed height. |

**Status pill rule:** a pill appears only for a state that needs attention: **Update** and live **Installing / Updating N%**.
"Installed" has no pill, because the green Play button already says it. "Not installed" has no pill either, because the Available section and the Install button say it.
The same rule applies on Library cards and on the App page.

## Findings

### Library
1. **Filler subtitle.** "Your apps. Ready when you are." carried no information.
   *Fix:* the line now shows the library's state: "3 apps · 1 update", plus "offline" when the list comes from the cache or the bundled copy.
2. **Card had three competing rows.** The name, summary and pill were stacked in a column, with version and button on a separate row. The Play button floated away from its app, and the card was about 130pt tall for one app.
   *Fix:* one row: 56pt icon | name / summary / meta line (with an attention pill inline) | button centred vertically.
3. **Redundant "Installed" pill next to Play.** Removed under the pill rule.
4. **Empty states were broken.** `lastError ?? "Loading…"` showed "Loading…" forever when the manifest had no apps, and a failed load showed raw error text with no way out.
   *Fix:* three proper states, each with an icon, a title, a message and an action:
   - loading: spinner;
   - error: "Couldn't load your library", with **Try again** and **Settings**;
   - empty: "No apps yet", with **Settings**.
5. **Section rhythm** was 20pt (not on the grid). It is now 24 between sections and 12 from header to card.

### App page
6. **Content ran under the floating tab bar.** The scroll content now ends with 40pt of clearance below the last card, on top of the safe area, which already includes the iOS 26 tab bar and the download-bar inset. No tab-bar height is hardcoded. Content passing under the glass while scrolling is normal for iOS 26.
7. **"Source: raw.githubusercontent.com" meant nothing.** Row dropped. The developer is already under the title.
8. **The no-art hero was an empty purple-grey blur.** A blurred, near-black icon always gives grey mush.
   *Fix:* the no-art hero is now designed rather than left empty:
   - navy base;
   - crowBlue glow from the top left, and a faint tint taken from the icon;
   - a 3% diagonal line pattern drawn with `Canvas`;
   - an edge vignette.

   Height is 260pt only for real art, 200pt for a blurred screenshot, and 180pt for no art.
9. **Hard seam where the hero ended.** The hero faded to opaque `crowBG`, but the page gradient behind it is already darker at that height.
   *Fix:* the hero is now masked to transparent, so it dissolves into whatever is behind it.
10. **"Updated" row and the "What's new" date were both the last *install* date.**
    *Fix:*
    - "What's new" now shows the version, as in the mockup.
    - The row is labelled "Last installed".
11. **Pill under the title** follows the pill rule (Update / Updating only).
12. **Type sizes** were fixed `.system(size:)` values that ignored Dynamic Type. Moved to the ladder above.

### Buttons
13. **Play contrast.**
    - White on `#3FBF6A` was about 2.6:1. The Play gradient is now `#2BA358` to `#1B7A3E`, about 3.1:1 at the top and 4.5:1 or better mid-gradient. 17pt semibold counts as large text.
    - The emerald family is kept. `crowGreen` and `crowGreenText` stay for checks.
14. **Disabled state.** At 75% opacity a disabled Install still looked tappable. Disabled is now 45%, and pressed is 75%.

### Download bar
15. **Fixed 53pt height** (off-grid, and it would clip at large Dynamic Type).
    *Fix:* `minHeight` 56.
16. **Hierarchy.** The title was 13pt and the status 12pt. The bar now uses headline-sized type: 15 semibold title and 13 status.
17. **Separators.** The status line used " - " while everything else uses " · ". Unified.
18. **iOS 26.** A full-bleed strip glued above the floating pill tab bar looked like a leftover.
    *Fix:* on iOS 26 the bar is a floating card: 14 radius, 12pt side margins, progress line clipped to the card.
    iOS 15 to 18 keep the docked strip with a top hairline, as in the mockup.
19. **Error state.** By design, a failure clears the bar and raises the alert. No separate error bar.

### Downloads
20. **Cancel was not full-width.** `.frame(maxWidth:)` on a compact button does not widen its background.
    *Fix:* it now uses the full-size plain button.
21. **"Active" card saying "Nothing is downloading."** Hidden when nothing is active. The header line says "Nothing downloading".
22. **Completed check** used `crowGreen`, which is low contrast at small size. It now uses `crowGreenText`, the same as the pills.
23. **Small 11pt captions** ("Download speed", ETA) moved to the 13pt meta size.

### Settings sheet
24. **"Loaded 1 app(s) from remote."**
    - It is now "1 app loaded", with correct plurals.
    - If the load failed, it says "Offline – showing the saved list" or "Offline – showing the built-in list" instead.
25. **Loose layout.**
    - The URL field and its actions are grouped in a card with a footer.
    - "About" is a titled card.
    - The return key on the URL field reloads.

### Alerts
26. Native alerts are kept. Store messages already read as full sentences.

### Launch cover (NOT changed: lives in `Views/LCTabView.swift`, which this pass may not touch)
27. The Play cover is a bare spinner, regular body text and a tiny footnote "Hide" link (tap target under 44pt).
    Suggested change, owner to apply or allow: replace the overlay body with a centred `CrowIconView`-style stack in this order:
    - spinner;
    - `.headline` launch text in white;
    - `Button("Cancel")` with `.frame(minHeight: 44)` in crowBlue.

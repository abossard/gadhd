# Visual and Interaction Design Research for an ADHD-Compatible macOS Menu-Bar Work Tracker

**Target path:** `docs/adhd-visual-design-research.md`  
**Research date:** 2026-12-09  
**Product scope:** GADHD, a native macOS menu-bar popover and companion panel for tracking assigned GitHub issues and pull requests.

## Executive Summary

The previous dark prototype failed because it combined four high-friction visual defects: tiny 10 pt text, low-contrast muted ink on dark surfaces, dense borders and badge walls, and an unfiltered list of 140 items. Cognitive psychology, vision science, accessibility standards, and native macOS product craft all point to the same correction. A calm, warm, visually clear interface reduces extraneous cognitive load and lowers the emotional barrier to starting work.

This report synthesizes peer-reviewed studies in working memory, visual crowding, color emotion, display polarity, and adult ADHD task management with W3C WCAG 2.2, W3C COGA, Apple Human Interface Guidelines (HIG) for macOS, the British Dyslexia Association (BDA) Style Guide, and primary design notes from Linear, Things 3, Bear, Tiimo, and Structured.

Every section separates three claim types:

- **Fact:** A verified finding, guideline, or specification from a cited primary source.
- **Inference:** An engineering or UX conclusion that applies verified facts to GADHD.
- **Design Rule:** A concrete, testable requirement for the macOS SwiftUI interface.

**Medical scope notice:** Software design does not diagnose, treat, or cure ADHD. The rules in this report reduce avoidable visual friction and executive-function overhead for users who benefit from calm, structured interfaces.

---

## 1. Cognitive Load, Visual Clutter, and Crowding

### 1.1 Why Dense Rows, Pill Walls, Dividers, and 140-Item Lists Trigger Freeze

**Fact.** Human working memory holds an average of 3 to 5 discrete chunks at one time, with an individual range of 2 to 6 chunks, when rehearsal and recoding are blocked [1].

**Fact.** Cognitive Load Theory shows that working memory has a fixed capacity. Extraneous visual and navigational processing consumes working memory and leaves less capacity for the actual task [2].

**Fact.** Meta-analytic evidence shows that ADHD involves impairments across multiple working memory components, independent of general intellectual ability or comorbid language disorders [3].

**Fact.** Rosenholtz, Li, and Nakano (2007) defined three quantitative measures of visual clutter: Feature Congestion, Subband Entropy, and Edge Density [4]. All three measures rise monotonically as display item count grows, and all three predict slower visual search and higher contrast thresholds [4]. Reducing unnecessary colors and visual edges significantly lowers measured clutter (gray-map Feature Congestion M = 5.1 vs. full-color map M = 6.3, p < .01; Subband Entropy M = 3.4 vs. 4.1, p < .01) [4].

**Fact.** Visual crowding sets a fundamental limit on conscious object recognition and reading across the visual field [5][6]. Under Bouma's law, recognition depends mainly on spacing relative to nearby flankers, not on object size alone [5]. Crowding worsens when adjacent elements share similar shapes, sizes, colors, and borders, and weakens when elements have clear spacing and distinct visual form [5][6].

**Fact.** A meta-analysis of 99 observations by Chernev, Böckenholt, and Goodman (2015) found that large option sets reliably cause choice overload when four conditions occur together: high choice-set complexity (many attributes per item), high decision difficulty, uncertain preference, and an unclear decision goal [7].

**Fact.** Emotion dysregulation is common in ADHD across the lifespan [8]. When negative emotional stimuli enter a working memory task, people with ADHD show lower activation in prefrontal control regions and poorer task performance [8].

**Fact.** Procrastination acts primarily as short-term mood repair to escape aversive emotions such as overwhelm, anxiety, and self-blame [9]. In adult ADHD coaching literature, Brendan Mahan names the accumulated emotional barrier to task initiation the "Wall of Awful" [10]. This term is a clinician and coaching metaphor, not a formal diagnostic category.

**Fact.** In a 2026 ACM CSCW study of 42 adults with ADHD (22 interviews and 20 speed-dating sessions), Chen, Meng, and Nie found that unacknowledged overwhelm and planning regret rapidly trigger tool abandonment [11].

**Fact.** W3C COGA warns against dense text with little white space, unclear section boundaries, and flat designs where content blocks visually merge [12].

**Inference.** Showing 140 GitHub items with five metadata pills, hairline rules, repository prefixes, and timestamp strings activates every freeze trigger at once:

1. Row dividers and pill outlines inflate Edge Density and Feature Congestion [4].
2. Repeated rounded pills of identical height crowd adjacent text under Bouma's law [5][6].
3. Exposing 140 multi-attribute items satisfies all four choice-overload moderators in Chernev et al. (2015) [7].
4. The resulting visual overload triggers negative affect, which degrades prefrontal task initiation [8][9][11].

### 1.2 Viewport Chunk Limits, Whitespace Ratios, and Focus Separation

**Fact.** Chaparro et al. (2004) compared four whitespace layouts (margins and leading) for screen reading [13]. Pages with margins and comfortable leading produced higher comprehension, higher user satisfaction, and lower perceived eyestrain than cramped layouts without margins, though reading speed was slightly slower in that small sample (n = 19) [13]. No universal "20% comprehension boost" rule exists for general UI whitespace; claims of a 20% gain trace back to a small hypertext study on older adults and do not establish a fixed whitespace percentage for desktop apps [13].

**Fact.** W3C COGA advises generous white space around objects, headings, and content blocks so users can see page structure at a glance, while cautioning against excess empty space that pushes primary content below the scroll fold [12].

**Fact.** Linear's 2026 interface refresh explicitly pruned proliferating borders and separators ("Structure should be felt not seen"), dimmed navigation chrome so active work dominates ("Don't compete for attention you haven't earned"), and removed colored icon pills that added visual noise [14].

**Fact.** Things 3 (two-time Apple Design Award winner) separates daily execution ("Today") from the larger backlog so users act on a short list while keeping quick jump controls to projects, areas, and tags [15][16].

**Fact.** Structured reduces planning noise by showing a clean, linear sequence built one item at a time instead of a crowded multi-column dashboard [17].

**Inference.** A macOS menu-bar popover (typically 420 to 460 pt wide by 560 to 640 pt tall) cannot safely display dozens of rows at once. Keeping 35% to 45% of the canvas open through outer margins (16 pt), section gaps (14 to 16 pt), and internal card padding (12 to 14 pt) provides clear grouping without hiding primary content below the fold. Separating a bounded "Now" focus area (1 to 3 items) from a calm "Up Next" queue aligns directly with Cowan's 3 to 5 chunk working-memory capacity [1] while preserving full access to all assigned work.

### 1.3 Concrete Design Rules: Visual Budget and Queue Architecture

| Surface Zone | Design Rule | Rationale |
|---|---|---|
| **Focus Zone ("Right Now")** | **Design Rule.** Display 1 to 3 user-pinned or next-action items at the top of the popover. Cap pinned focus slots at 3 items. | Matches working memory chunk limits (3 to 5 chunks) and creates an immediate starting anchor [1]. |
| **Visible Rows per Viewport** | **Design Rule.** Show 5 to 7 rows in the initial viewport (1 to 3 in "Right Now", 3 to 5 in "Queue") with smooth scrolling for the rest. Never compress rows to fit 15+ items onscreen. | Prevents Edge Density saturation and visual crowding [4][5][6]. |
| **Queue Count Presentation** | **Design Rule.** Never show a giant red badge or alarming banner reading "140 OPEN ITEMS." Show a quiet, low-emphasis summary caption in secondary text (for example, `3 in Focus · 137 in Queue`). | Prevents aversive emotional spike and choice-overload paralysis [7][8][9]. |
| **Metadata per Row** | **Design Rule.** Cap each row at 2 text lines and 3 semantic units: (1) status icon + cleaned title, (2) short `repo #123` + relative age, and (3) at most 1 quiet tag or parent indicator. Hide extra labels until hover or row expansion. | Cuts attribute complexity per option and stops pill-wall crowding [4][5][7]. |
| **Dividers and Borders** | **Design Rule.** Remove full-width 1 px horizontal hairlines between every row. Separate sections with 14 to 16 pt vertical space and subtle tonal surface shifts. Use inset dividers only at 6% to 8% opacity if rows sit on one flat surface. | Lowers Edge Density and matches Linear's border pruning [4][14]. |
| **Margins and Padding** | **Design Rule.** Use 16 pt outer popover padding, 12 to 14 pt internal padding for Focus cards, 10 to 12 pt vertical padding per queue row, and 8 to 10 pt spacing between adjacent elements. | Keeps every item inside an uncrowded visual window and improves comfort [5][12][13]. |

---

## 2. Typography and Readability on Desktop and macOS

### 2.1 Minimum Font Sizes on macOS and Why 10 pt `caption2` Fails

**Fact.** Apple's macOS Human Interface Guidelines define **13 pt** as the default system font size (`Body` Regular 13 pt with 16 pt line height; `Headline` Bold 13 pt with 16 pt line height) and **10 pt** as the absolute platform minimum (`Footnote`, `Caption 1`, and `Caption 2` Medium all use 10 pt with 13 pt line height) [18].

**Fact.** Apple's macOS HIG explicitly states: **"macOS doesn't support Dynamic Type"** [18]. Users cannot rely on an iOS-style system Dynamic Type slider to enlarge undersized macOS SwiftUI `caption2` labels.

**Fact.** Apple's HIG advises avoiding Ultralight, Thin, and Light font weights because thin strokes lose legibility, especially at small point sizes [18].

**Fact.** The British Dyslexia Association (BDA) Style Guide 2023 recommends **12 to 14 pt** for body text, **1.5 (150%)** line spacing, and headings at least **20% larger** than body text [19].

**Fact.** Rello and Baeza-Yates (2017) tested font size, character spacing, and color combinations across readers with and without dyslexia and found that larger font sizes and wider character spacing produce significantly faster reading for both groups [20].

**Fact.** Piepenbrock, Mayr, and Buchner (2014) showed that the legibility penalty of dark mode (negative polarity) increases linearly as character size shrinks [21]. Dobres, Chahine, and Reimer (2017) confirmed that small light-on-dark text suffers the worst legibility drop during quick glanceable reading [22].

**Inference.** Setting core metadata (repository names, issue numbers, labels, timestamps, parent titles) in 10 pt `.caption2` inside a dark popover combines three compounding penalties: the macOS floor size [18], the absence of macOS Dynamic Type [18], and the linear negative-polarity legibility penalty on small glyphs [21][22]. Using 13.5 to 14 pt for titles and 11.5 to 12 pt for secondary metadata eliminates eye strain immediately.

### 2.2 Line Height, Line Length, Contrast, Polarity, and Halation

**Fact.** WCAG 2.2 Success Criterion 1.4.12 (Text Spacing, Level AA) requires layouts to remain legible without clipping or overlap at 1.5x line height, 2x paragraph spacing, 0.12x letter spacing, and 0.16x word spacing [23]. Apple's HIG warns against tight leading whenever text spans three or more lines [18].

**Fact.** Dyson (2004) reviewed screen-reading layout studies and found that very narrow columns (around 35 characters per line) reduce reading efficiency compared to moderate line lengths of roughly 55 to 70+ characters per line [24].

**Fact.** WCAG 2.2 Success Criterion 1.4.3 (Level AA) requires a contrast ratio of at least **4.5:1** for normal text and **3:1** for large text (18 pt regular or 14 pt bold) [25]. SC 1.4.11 requires at least **3:1** non-text contrast for UI components, state indicators, and keyboard focus rings [26].

**Fact.** Apple's Dark Mode HIG requires at least **4.5:1** contrast across all appearances and explicitly advises: **"For custom foreground and background colors, strive for a contrast ratio of 7:1, especially in small text"** [27]. Apple also advises softening bright white areas in Dark Mode to prevent glow [27].

**Fact.** Piepenbrock et al. (2013, 2014) demonstrated the "positive polarity advantage": dark text on light backgrounds causes smaller pupil diameters, fewer spherical aberrations, sharper retinal images, and higher visual acuity and proofreading accuracy for both younger (18 to 33) and older (60 to 85) adults with normal or corrected-to-normal vision [21][28].

**Fact.** Bauer and Cavonius (1980) reported 26% higher reading accuracy with dark text on a light background than light text on a dark background [29]. In dark mode with pure white (`#FFFFFF`) on pure black (`#000000`), wider pupil aperture amplifies spherical aberration and astigmatic blur, creating bright text haloing ("halation") [28][30].

**Fact.** The BDA Style Guide 2023 advises against glaring pure white backgrounds for sensitive readers, recommending dark-colored text on a light off-white, warm cream, or soft pastel surface instead [19].

**Fact.** Linear's 2024 and 2026 design updates use the perceptually uniform **LCH** color space to keep perceived lightness consistent across surface elevations, shifting neutral grays slightly warmer while stopping before warm tones become muddy brown [14][31].

**Inference.** Both extremes fail readability:

- **Muddy low-contrast grey-on-brown** fails WCAG 4.5:1 [25] and blurs small letters in dark mode [21][22].
- **Harsh `#FFFFFF` on `#000000`** causes pupil-dilation halation and eye fatigue [27][28][30].
- **Stark `#000000` on `#FFFFFF`** creates bright glare for light-sensitive neurodivergent readers [19].

The target contrast band for primary text is **10:1 to 14:1** using soft charcoal ink on warm paper in Light Mode and crisp warm-white ink on deep charcoal-slate in Dark Mode. Secondary text must stay at **5.5:1 to 7.5:1** so it recedes clearly without turning muddy.

### 2.3 Weight Hierarchy, Tabular Numerals, and Messy Developer Metadata

**Fact.** Apple's `Text.monospacedDigit()` modifier renders digits at equal widths while keeping letters proportionally spaced [32]. This prevents numeric jitter and keeps issue numbers, counts, and timestamps aligned vertically.

**Fact.** Bear created a custom legibility-focused font (`Bear Sans`) that blends geometric warmth with disambiguated grotesque glyphs (`G, K, Q, a, k, t, u, y, M, g, 3, 4`) while letting users switch to system or custom fonts [33]. On macOS, Apple's variable `SF Pro` uses dynamic optical sizing and weight-matched SF Symbols automatically [18].

**Fact.** W3C COGA Objective 3 recommends clear, plain language and warns against unexplained codes, jargon, and visual symbols that interrupt scanning [12].

**Inference.** Raw GitHub titles often contain developer syntax noise: inline backticks (`` `auth_token` ``), colon shortcodes (`:bug:`, `:rocket:`), bracketed prefixes (`[WIP]`, `[chore]`), and verbose repository strings (`example-org/cli-extensions-workspace`). Leaving raw markdown tokens unformatted adds visual punctuation clutter and steals working memory during rapid scanning.

### 2.4 Concrete Design Rules: macOS Typography Scale and Metadata Hygiene

| Role | Size / Weight | Line Height | Target Contrast | SwiftUI Rule |
|---|---|---|---|---|
| **Popover Header / View Title** | 16 pt Semibold | 21 pt (1.31x) | 11:1 to 14:1 | **Design Rule.** Use SF Pro (`Font.system(size: 16, weight: .semibold)`). Never use Thin or Light. |
| **Section Heading ("Right Now", "Queue")** | 12 pt Semibold | 16 pt (1.33x) | 6.5:1 to 8:1 | **Design Rule.** Use sentence case or small tracked caps (+0.4 pt tracking) with a quiet tabular count. |
| **Focus Task Title** | 14 pt Semibold | 20 pt (1.43x) | 11:1 to 14:1 | **Design Rule.** Allow up to 2 lines; never truncate line 1 prematurely. |
| **Queue Row Title** | 13.5 pt Medium | 19 pt (1.41x) | 11:1 to 14:1 | **Design Rule.** Above Apple's 13 pt Body default [18]; allow up to 2 lines before tail ellipsis. |
| **Primary Metadata (`repo #412`, Parent)** | 12 pt Regular | 17 pt (1.42x) | 5.5:1 to 7.5:1 | **Design Rule.** Never drop core readable metadata below 11.5 pt. Ban 10 pt `caption2` for anything users must read. |
| **Counts, Issue Numbers, Timestamps** | 12 pt Regular | 16 pt (1.33x) | 5.5:1 to 7.5:1 | **Design Rule.** Apply `.monospacedDigit()` on every number, count, `#ID`, and age string [32]. |
| **Line Length** | 45 to 68 chars | 1.4x to 1.5x | See above | **Design Rule.** Keep row title containers between 320 and 390 pt wide inside a 440 to 460 pt popover so titles read in 1 to 2 comfortable lines [24]. |
| **User Text-Size Scaling** | +0% / +15% / +30% | Proportional | Preserved | **Design Rule.** Provide an in-app Text Size comfort toggle (`Standard`, `Comfortable`, `Large`) because macOS lacks system Dynamic Type [18]. |

**Design Rules for Messy Developer Metadata:**

1. **Strip raw backticks in titles:** Render `` `foo_bar` `` either as clean plain text (`foo_bar`) or with a subtle monospace font shift without noisy backtick characters or heavy shaded boxes.
2. **Convert standard GitHub emoji shortcodes:** Map common shortcodes (`:bug:`, `:sparkles:`, `:warning:`) to clean Unicode glyphs or strip unknown `:custom_org_emoji:` codes from the list row (keep the exact raw title in the detail popover or tooltip).
3. **Shorten verbose `org/repo` names:** Show only the repository name (`cli-extensions`) in each row when the active filter already scopes to one organization, or show `repo #123` with the organization name muted or revealed on hover. When repository names exceed 24 characters, apply middle truncation as recommended by Apple HIG Lists and Tables [34].
4. **Normalize bracketed prefixes:** Keep meaningful issue tags like `[RFC]` readable, or parse `[WIP]` / Draft PR states into the single leading status icon so the title starts with the actual task verb.

---

## 3. Friendly, Warm, Brilliant Aesthetics Without Clutter or Slop

### 3.1 Science of Warmth, Calmness, and Perceived Usability

**Fact.** Tractinsky, Katz, and Ikar (2000) demonstrated a strong positive correlation between perceived interface aesthetics and perceived usability both before and after hands-on use ("what is beautiful is usable") [35].

**Fact.** Tuch et al. (2009, 2012) found that high visual complexity harms user pleasure, elevates physiological arousal, lowers recognition accuracy, and produces negative first impressions [36][37]. Interfaces with low-to-medium visual complexity and high prototypicality (native, familiar conventions) achieve the best impressions [36].

**Fact.** Valdez and Mehrabian (1994) measured emotional responses to color brightness (B) and saturation (S) under the Pleasure-Arousal-Dominance model [38]. They found two strong linear relationships:

- `Pleasure = 0.69B + 0.22S` (brighter surfaces feel substantially more pleasant).
- `Arousal = -0.31B + 0.60S` (high saturation and darkness drive physiological arousal and stimulation) [38].

Blue, blue-green, green, and muted purple-blue hues rated most pleasant, while intense yellow-green rated most arousing and least pleasant [38].

**Fact.** Apple's Materials and Color HIG instructs developers to use standard materials and semantic background tiers (`primary`, `secondary`, `tertiary`) to establish hierarchy through soft tonal layering instead of heavy boxes, and to apply accent color sparingly only to primary actions or meaningful status indicators [39][40].

**Fact.** Linear's 2026 design refresh explains how to avoid sterile coldness without becoming muddy: move default grays slightly warm while keeping saturation low, dim secondary chrome so active items stand out, and replace harsh hairline grids with rounded, low-contrast containers [14].

**Fact.** Tiimo (2024 Apple Design Award Finalist for Inclusivity; 2025 iPhone App of the Year) emphasizes gentle visual cues, warm approachable color coding, and adaptive calm structure co-designed with neurodivergent users rather than punitive dashboards or childish gamification [41][42].

**Inference.** "Friendly, warm, and brilliant" does not mean glowing gradients, neon cyberpunk glows, floating confetti, or cartoonish mascots (which create sensory overload and feel like generic AI templates). Instead, warmth and brilliance come from four disciplined craft choices:

1. **Warm-neutral tonal layering** (soft warm paper canvas in Light Mode; deep crisp warm charcoal in Dark Mode, never muddy brown).
2. **Low-saturation surfaces paired with one cheerful, purposeful accent** (for example, calm warm indigo or ocean teal for focus/selection, plus soft sage green for done/open-ready states and warm amber for review-needed states).
3. **Soft geometry and generous breathing room** (10 to 12 pt corner radii on cards, 16 pt outer margins, zero nested double-boxes).
4. **Native macOS materials and typography** (SF Pro, weight-matched SF Symbols, subtle hover highlights, crisp focus rings) so the app feels handcrafted for macOS [18][39][40].

### 3.2 Concrete Design Rules: Tonal Layering and Color Tokens

**Design Rule.** Follow the system appearance (`Light`, `Dark`, or `Auto`) by default, and allow a quiet comfort preference in Settings so light-sensitive and astigmatic users can choose what works best [19][27][30].

**Design Rule.** Use **3 tonal layers** and **zero stacked box borders** (no card inside a bordered panel inside a bordered container):

| Elevation Layer | Warm Light Mode (Default Calm Daylight) | Crisp Warm Dark Mode (Zero Halation, Zero Mud) | Contrast / Purpose |
|---|---|---|---|
| **Layer 0: Popover Canvas** | `#F7F5F0` (warm alabaster paper, avoids pure `#FFFFFF` glare [19]) | `#18191C` (neutral-warm deep charcoal, avoids `#000000` halation [27][30]) | Soft base surface; zero background patterns [19]. |
| **Layer 1: Elevated Card ("Right Now" & Input)** | `#FFFFFF` with subtle `0 1px 3px rgba(28, 25, 23, 0.06)` shadow and 1 px `#E7E3DA` rim | `#222429` with subtle 1 px `#30333B` top/edge rim | Lifts the 1 to 3 Focus items cleanly off the canvas without thick borders [14]. |
| **Layer 2: Interactive Hover / Soft Chip Fill** | `#EFECE4` (subtle warm stone tint) | `#2B2E35` (elevated slate hover) | Signals interactivity softly without bright boxes. |
| **Primary Ink (Titles)** | `#1C1B18` (soft charcoal, ~15.5:1 on `#FFFFFF`, ~14.2:1 on `#F7F5F0`) | `#F2F1ED` (warm off-white, ~14.7:1 on `#18191C`, ~13.0:1 on `#222429`) | Crisp legibility; avoids pure `#FFFFFF`/`#000000` harshness [19][27]. |
| **Secondary Ink (Repo, Age, Counts)** | `#57534E` (warm stone gray, ~6.8:1 on `#F7F5F0`, ~7.4:1 on `#FFFFFF`) | `#A9ADB8` (crisp cool-warm silver, ~7.6:1 on `#18191C`, ~6.3:1 on `#222429`) | Clears Apple's 7:1 dark-mode goal [27] and WCAG 4.5:1 [25]; never muddy brown. |
| **Primary Accent (Focus Pin / Selected)** | `#2F6FED` or `#2563EB` (calm clear blue, >= 4.5:1 on light) | `#6EA0FF` (lifted soft sky blue, >= 6.8:1 on `#18191C`) | Single primary focal color; matches Valdez & Mehrabian pleasant blue range [38]. |
| **Semantic Status (Shape + Color)** | Open Issue: `#2E7D5B` (sage) + circle-dot icon; Open PR: `#6D4AFF` (soft violet) + branch icon; Needs Review / Waiting: `#B45309` (warm amber) + clock icon | Open Issue: `#5CC996`; Open PR: `#A78BFA`; Needs Review: `#F5B74F` | Always pair color with distinct SF Symbol shape [26][40]. Never rely on red-green alone [19][40]. |

**Design Rule.** Ban decorative AI-slop patterns:

- No multi-color neon gradients behind text or cards.
- No pulsing badges, animated streaks, or XP counters.
- No custom colored square backgrounds behind every single icon (follow Linear's 2026 cleanup [14]).
- No heavy 1 px dark borders around every chip, button, and list item.

---

## 4. Effortless Focus and Low-Friction Filtering

### 4.1 Progressive Disclosure, Search First, and Zero Modal Mazes

**Fact.** Jakob Nielsen's Progressive Disclosure research shows that splitting core frequent controls from rare secondary controls improves learnability, efficiency, and error rates for both novices and experts [43]. Crucially, usability drops sharply beyond **2 levels of disclosure** because users lose track of where they are [43].

**Fact.** Apple's Search Fields and Searching HIG recommends:

1. Give search a single predictable location at the top of the view [44][45].
2. Start filtering immediately as the user types [44].
3. Default to a broad scope and let users refine with a scope bar or tokens [44].
4. Always keep the active search scope visibly stated [45].

**Fact.** Apple's Popovers HIG explicitly forbids cascading popovers: **"Show one popover at a time. Never show a cascade or hierarchy of popovers, in which one emerges from another"** [46].

**Fact.** Apple's Accessibility HIG requires default macOS controls of **28 x 28 pt** (minimum **20 x 20 pt**), with roughly 12 pt padding around bezeled controls [47]. WCAG 2.2 SC 2.5.8 requires pointer targets of at least **24 x 24 CSS px** or equivalent 24 px spacing clearance [48].

**Fact.** W3C COGA Objective 6 ("Ensure processes do not rely on memory") and Objective 5 ("Help users focus") specify that users must recognize current filters and recover from mistakes without memorizing syntax or hidden filter states [12][49].

**Inference.** In a macOS menu-bar popover, opening a second nested popover or multi-tab modal sheet to pick labels, repos, and issue types violates Apple's Popovers HIG [46], breaks working memory [1][49], and creates visual glitches. Instead, GADHD should use **exact 2-level progressive disclosure inside the same calm popover**:

- **Level 1 (Always visible, 1 clean bar):** Instant search input (`⌘F`) + a single quiet `Filter` toggle button showing an active count dot only when filters are active, plus a 1-line plain-text active scope ribbon when narrowed (for example, `Open · my-repo · bug` with a one-click `Reset` button).
- **Level 2 (Inline slide-down drawer, never a nested popover):** Clicking `Filter` expands one calm inline panel inside the popover with clear grouped controls for Organization, Repository (scoped to chosen org), State, Kind (All / Issues / PRs), Label, and Issue Type. Every choice updates the list live with zero "Apply" submit friction.

### 4.2 Handling Parent and Feature Context Without Row Clutter

**Fact.** Apple's Lists and Tables HIG recommends keeping row text succinct and flat for rapid scanning, revealing secondary hierarchy or long details only on selection [34].

**Fact.** W3C COGA Objective 2 recommends clear headings and breadcrumbs so distracted users can re-orient immediately without digging through menus [12].

**Inference.** GitHub parent issues and feature epics provide vital orientation ("why does this small task matter?"), yet repeating a full epic breadcrumb box on every row turns a calm list into visual clutter [4]. Showing parent context cleanly requires hierarchy restraint:

- Keep the queue **flat** so assigned sub-tasks are never hidden inside collapsed trees.
- Display the immediate parent title only when present, as a single quiet inline cue on line 2 (`↳ OAuth token refresh`) or as a subtle section header when the user toggles "Group by parent" (optional, off by default).

### 4.3 Concrete Design Rules: Filtering and Parent Context

1. **Design Rule.** Place one instant search field (`Search title, repo, or #number…`) directly below the popover header. Filter live on every keystroke with `< 50 ms` perceived latency and a clear (`×`) button [44].
2. **Design Rule.** Limit Level 1 filter chrome to two elements: the search box and one `Filter` disclosure button (or a 3-way segmented pill `All / Issues / PRs` only if it fits without crowding). Never display 6 dropdown menus permanently across the top bar [43].
3. **Design Rule.** Expand secondary filters (`Organization`, `Repository`, `State`, `Label`, `Issue Type`) in one inline drawer inside the menu-bar popover. Never launch a popover from inside a popover or force a modal settings dialog to filter the list [46].
4. **Design Rule.** Scope Repository and Label options dynamically to the currently selected Organization so users never scroll through hundreds of unrelated entries [7][49].
5. **Design Rule.** When any filter is active, render one plain-language scope summary strip above the list (for example: `Showing 6 open bugs in gadhd` + one `Clear` button). Keep `Clear` at least `28 x 28 pt` hit area [47][48].
6. **Design Rule.** When `Issue Type` is active, state quietly inside the scope strip that pull requests are hidden because GitHub issue types apply only to issues [49].
7. **Design Rule.** Show immediate parent context as one subtle 12 pt line (`↳ Parent title`, max 42 chars with ellipsis) only on rows that have a parent, or reveal full parent details on row expansion. Never draw a boxed badge around parent titles [4][34].

---

## 5. Friendly Emotional Tone, Micro-Feedback, and Calm Loading

### 5.1 Non-Punitive Tone, Soft Resets, and Positive Visual Anchors

**Fact.** Chen, Meng, and Nie (2026) found that adults with ADHD experience sharp cycles of over-planning, regret, and shame when productivity tools judge missed tasks or enforce rigid streaks [11]. Participants strongly valued **"soft resets"** that let them re-engage without guilt, while rejecting tools that felt surveillance-like or cognitively heavy [11].

**Fact.** Spiel et al. (2022) and Stefanidi et al. (2022) showed that much prior ADHD technology research excluded neurodivergent end users and leaned toward normative compliance or child-oriented gamification [50][51]. Adults with ADHD benefit from respectful, flexible, user-controlled scaffolds [11][50].

**Fact.** Apple's Writing HIG states that error and status text should avoid blaming the user, avoid insincere exclamations like "Oops!" or "Uh-oh!", use clear active verbs, and give direct next steps on empty screens [52].

**Fact.** Nielsen Norman Group's empty-state research (Kaplan, 2021) establishes three strict requirements [53]:

1. Communicate honest system status so users know whether loading finished or an error occurred.
2. **Never flash an inaccurate "No items" empty state while data is still loading** (doing so erodes trust and triggers premature abandonment).
3. Provide contextual cues and a single direct button for the next action [53].

**Fact.** Apple's Accessibility HIG (Cognitive) explicitly warns against time-boxed auto-dismissing notifications or views, and requires honoring macOS `Reduce Motion` by replacing bounces and slide transitions with gentle fades [47].

### 5.2 Single Calm Loading State Instead of Competing Spinners

**Fact.** Nielsen Norman Group's progress-indicator research (Sherwin, 2014) sets clear timing thresholds [54]:

- **Under 1.0 second:** Do **not** show a spinner; brief flashing animations cause distraction and anxiety.
- **2 to 10 seconds:** Use one calm looped indicator with a short status phrase (for example, `Syncing GitHub…`).
- **Over 10 seconds:** Switch to a determinate progress indicator or specific step message (for example, `Checking 3 of 5 repositories…`) [54].

**Fact.** Apple's Progress Indicators HIG requires displaying progress indicators in **one consistent location** and avoiding shape switches between circular spinners and linear bars [55].

**Inference.** Showing simultaneous spinning icons in the menu bar, inside the header refresh button, inside each filter dropdown, and across a skeleton list creates peripheral motion that directly hijacks ADHD attention. One calm, predictable loading spot (and keeping cached items visible during background refresh) preserves orientation and calm.

### 5.3 Concrete Design Rules: Tone, Empty States, Micro-Feedback, and Loading

| State / Interaction | Design Rule | Example Copy / Behavior |
|---|---|---|
| **Loading (Cold Start > 400 ms)** | **Design Rule.** Display one quiet inline progress bar or single subtle spinner in the header status slot with a brief plain label. Never show 2+ spinners simultaneously. Never show "No items" before sync completes [53][54][55]. | `Checking assigned work…` |
| **Background Refresh (Cached Data Present)** | **Design Rule.** Keep existing rows stable and interactive while refreshing silently. Show one subtle, non-jumping status dot or tiny spinner in the header refresh slot only if sync exceeds 1 second [54][55]. | Quiet icon rotation only; list never blanks out or jumps. |
| **Empty Focus Zone ("Right Now")** | **Design Rule.** Use warm, inviting copy that teaches the interaction with zero pressure [52][53]. | `Pick 1 to 3 items to focus on now.` (plus quiet `Pin` icon on row hover). |
| **Empty Queue (All Clear)** | **Design Rule.** Celebrate gently without infantilizing confetti or fake urgency [11][52]. | `All clear. No open assigned items right now.` |
| **Empty Filter Result** | **Design Rule.** Distinguish filtered emptiness from a truly clear queue and place one obvious recovery button directly below the message [53]. | `No items match these filters.` + `[Clear filters]` button. |
| **Partial Token / Auth Error** | **Design Rule.** Name the exact cause without blame or cute exclamations, preserve current filters, and offer one clear repair action [52]. | `Token expired. Reconnect GitHub to refresh your list.` + `[Reconnect]` button. |
| **Focus / Completion Micro-Feedback** | **Design Rule.** Give one calm, immediate visual confirmation (a crisp 180 ms checkmark tint or soft highlight fade, or instant crossfade when `Reduce Motion` is enabled). Never show guilt metrics, overdue red counters, or broken streak warnings [11][47]. | Soft sage checkmark fade + optional `Undo` pill that stays until dismissed or replaced (never a 1-second disappearing toast [47]). |
| **Soft Reset Action** | **Design Rule.** Provide a calm one-click `Clear Focus` action in the "Right Now" header so users can start fresh any morning without guilt or manual cleanup [11]. | `Fresh start` / `Clear focus` (moves items peacefully back to Queue). |

---

## 6. Contrary Evidence, User Divergence, and Limits of Research

A trustworthy design specification must document where ADHD users disagree and what research cannot prove.

### 6.1 Where ADHD Users Diverge

**Fact.** Optimal Stimulation Theory (Zentall & Zentall, 1983) explains that both **sensory over-stimulation** and **sensory under-stimulation** impair attention and self-regulation [56].

**Fact.** Panagiotidi, Overton, and Stafford (2018, 2020) found a strong positive correlation between adult ADHD traits and atypical sensory experiences (`r(234) = 0.57, p < 0.001`), spanning both sensory hypersensitivity (glare, harsh contrast, busy motion) and sensation-seeking [57][58].

**Fact.** Contrast polarity evidence cuts both ways depending on vision and context:

- **Light Mode (positive polarity)** yields better visual acuity, proofreading accuracy, and small-text legibility for normal-vision adults [21][22][28].
- **Dark Mode (negative polarity)** improves reading rates for users with cloudy ocular media such as cataracts [30], reduces screen glare for light-sensitive users [17][19], and produced choroidal thickening (protective against myopia signals) in a small short-term study (n = 7) by Aleman, Wang, and Schaeffel (2018) [30][59].

**Fact.** Chen, Meng, and Nie (2026) explicitly concluded that **"adults with ADHD do not benefit from a uniform model of task-management support"** and emphasized user control over cue salience and layout comfort [11]. W3C COGA Objective 8 likewise mandates supporting adaptation and personalization [49].

**Inference.** Designing a single rigid theme or fixed density will alienate part of the ADHD audience:

- Some developers need **Warm Light Mode** for crisp acuity and low halation; others experience glare or eye fatigue in daylight themes and require **Crisp Warm Dark Mode**.
- Some users want **generous airy rows** (5 to 6 per view) to stop crowding; power users triaging a release may occasionally want **slightly tighter spacing** without losing legibility.
- A completely monochrome, zero-color UI can feel **under-stimulating** and flat, causing icons and priorities to blur together [12][56], whereas rainbow badge walls cause **over-stimulation** [4][38].

### 6.2 Concrete Design Rules for User Divergence

1. **Design Rule.** Ship **both** a calibrated Warm Light palette and a calibrated Crisp Warm Dark palette that follow macOS system appearance automatically, with an optional override in Settings [27][30].
2. **Design Rule.** Keep **Calm Airy** as the default spacing and **13.5 pt** title size, and offer a single two-option Comfort setting (`Calm` vs. `Compact`, plus `Standard` / `Large` text size) rather than 30 complex appearance sliders [11][49].
3. **Design Rule.** Respect macOS system accessibility toggles automatically: `Increase Contrast`, `Reduce Transparency`, `Reduce Motion`, and `Differentiate Without Color` [27][40][47].

### 6.3 Medical and Evidence Limits

- **No medical or clinical claims:** Peer-reviewed HCI and cognitive studies support reducing extraneous visual load, visual crowding, and shame-based feedback, yet **no clinical trial proves that a specific UI theme, font size, or popover layout treats, cures, or clinically improves ADHD symptoms**.
- **Adult HCI sample limits:** As Spiel et al. (2022) documented, the majority of historical ADHD technology papers studied children rather than adult software developers [50]. Newer adult studies such as Chen et al. (2026) use qualitative interviews and speculative speed-dating (n = 42), not long-term randomized controlled trials [11].
- **Validate with real users:** Following W3C COGA ("Test with real users") [49] and Spiel et al. [50], every default in GADHD (popover width, 1 to 3 focus slots, warm-paper vs. warm-charcoal contrast, and metadata trimming) must be tested with actual users in daily GitHub workflows rather than treated as settled dogma.

---

## 7. Consolidated Design Blueprint for GADHD

| Dimension | Reject (Previous Prototype Failure) | Adopt (Research-Grounded Rule) |
|---|---|---|
| **Surface & Palette** | Dark muddy brown-grey with low-contrast ink and heavy nested borders | Warm Light (`#F7F5F0` canvas, `#FFFFFF` focus cards, `#1C1B18` ink) + Crisp Warm Dark (`#18191C` canvas, `#222429` focus cards, `#F2F1ED` ink); 3 tonal layers, no hairline grids |
| **Typography** | 10 pt `.caption2` for core metadata; cramped leading | Titles 13.5 to 14 pt (`Medium`/`Semibold`), metadata 12 pt (`Regular`, never < 11.5 pt), line height ~1.4x, `.monospacedDigit()`, in-app text size comfort control |
| **Contrast** | Muddy < 4:1 secondary text OR harsh `#FFFFFF` on `#000000` | Primary text 11:1 to 14:1; secondary text 5.5:1 to 7.5:1 (meets WCAG AA 4.5:1 and Apple's 7:1 Dark Mode target); UI controls >= 3:1 |
| **Information Architecture** | Flat wall of 140 noisy items with badge piles | Bounded **Right Now** section (1 to 3 pinned/next items) above a calm **Queue** (5 to 7 total rows visible per viewport); quiet count summary |
| **Row Content** | 5+ pills, raw backticks, `:shortcodes:`, full `org/long-repo-name` | Max 2 lines and 3 units: status SF Symbol + sanitized title, shortened `repo #123` + age, max 1 quiet parent or tag cue |
| **Filtering & Search** | Multi-dropdown clutter or cascading popovers/modals | Level 1: instant search + single `Filter` toggle + plain-language active scope strip with `Clear`. Level 2: single inline slide-down filter drawer (zero nested popovers) |
| **Loading & Feedback** | Multiple competing spinners; harsh errors or fake "No items" flash | One calm header loading slot (hidden under 1s when refreshing cached data); honest distinct empty states; gentle `Clear focus` soft reset; zero streaks or punitive metrics |

---

## References

1. Cowan, N. (2001). The magical number 4 in short-term memory: A reconsideration of mental storage capacity. *Behavioral and Brain Sciences*, 24(1), 87-114. DOI: `10.1017/S0140525X01003922`. URL: https://resolve.cambridge.org/core/services/aop-cambridge-core/content/view/44023F1147D4A1D44BDC0AD226838496/S0140525X01003922a.pdf/magical_number_4_in_shortterm_memory_a_reconsideration_of_mental_storage_capacity.pdf (Accessed: 2026-12-09).
2. Sweller, J. (1988). Cognitive load during problem solving: Effects on learning. *Cognitive Science*, 12(2), 257-285. URL: https://philpapers.org/rec/SWECLD (Accessed: 2026-12-09).
3. Martinussen, R., Hayden, J., Hogg-Johnson, S., & Tannock, R. (2005). A meta-analysis of working memory impairments in children with attention-deficit/hyperactivity disorder. *Journal of the American Academy of Child & Adolescent Psychiatry*, 44(4), 377-384. URL: https://www.sciencedirect.com/science/article/pii/S0890856709614891 (Accessed: 2026-12-09).
4. Rosenholtz, R., Li, Y., & Nakano, L. (2007). Measuring visual clutter. *Journal of Vision*, 7(2):17, 1-22. DOI: `10.1167/7.2.17`. URL: https://jov.arvojournals.org/article.aspx?articleid=2122001 (Accessed: 2026-12-09).
5. Pelli, D. G., & Tillman, K. A. (2008). The uncrowded window of object recognition. *Nature Neuroscience*, 11(10), 1129-1135. PMCID: PMC2772078. URL: https://pmc.ncbi.nlm.nih.gov/articles/PMC2772078/ (Accessed: 2026-12-09).
6. Whitney, D., & Levi, D. M. (2011). Visual crowding: A fundamental limit on conscious perception and object recognition. *Trends in Cognitive Sciences*, 15(4), 160-168. PMID: 21420894. URL: https://europepmc.org/article/MED/21420894 (Accessed: 2026-12-09).
7. Chernev, A., Böckenholt, U., & Goodman, J. (2015). Choice overload: A conceptual review and meta-analysis. *Journal of Consumer Psychology*, 25(2), 333-358. URL: https://www.sciencedirect.com/science/article/abs/pii/S1057740814000916 (Accessed: 2026-12-09).
8. Shaw, P., Stringaris, A., Nigg, J., & Leibenluft, E. (2014). Emotion dysregulation in attention deficit hyperactivity disorder. *American Journal of Psychiatry*, 171(3), 276-293. DOI: `10.1176/appi.ajp.2013.13070966`. URL: https://europepmc.org/article/MED/24480998 (Accessed: 2026-12-09).
9. Sirois, F., & Pychyl, T. (2013). Procrastination and the priority of short-term mood regulation: Consequences for future self. *Social and Personality Psychology Compass*, 7(2), 115-127. DOI: `10.1111/spc3.12011`. URL: https://eprints.whiterose.ac.uk/id/eprint/91793/ (Accessed: 2026-12-09).
10. Mahan, B. (ADHD Essentials). 5 Ways to Overcome The Wall of Awful. URL: https://www.adhdessentials.com/wp-content/uploads/5-Ways-to-Overcome-The-Wall-of-Awful.pdf (Accessed: 2026-12-09).
11. Chen, J., Meng, Y., & Nie, K. (2026). "Not Just Me and My To-Do List": Understanding challenges of task management for adults with ADHD and the need for AI-augmented social scaffolds. *CSCW 2026 / ACM*. DOI: `10.1145/3816978`, arXiv DOI: `10.48550/arXiv.2603.17258`. URL: https://arxiv.org/abs/2603.17258v1 (Accessed: 2026-12-09).
12. W3C Cognitive and Learning Disabilities Accessibility Task Force (COGA). Making Content Usable for People with Cognitive and Learning Disabilities: Design Guide. URL: https://www.w3.org/TR/coga-usable/design_guide.html (Accessed: 2026-12-09).
13. Chaparro, B. S., Baker, J. R., Shaikh, A. D., Hull, S., & Brady, L. (2004). Reading online text: A comparison of four whitespace layouts. *Usability News*, 6(2). URL: https://www.academia.edu/127628452/Reading_online_text_A_comparison_of_four_whitespace_layouts (Accessed: 2026-12-09).
14. Aufmann, C., & Heckel, M. (2026, March 12). A calmer interface for a product in motion. *Linear*. URL: https://linear.app/now/behind-the-latest-design-refresh (Accessed: 2026-12-09).
15. Cultured Code. Things: To-Do List App for Mac & iOS. URL: https://culturedcode.com/things/ (Accessed: 2026-12-09).
16. Cultured Code. (2025, September). Things for OS 26. *Things Blog*. URL: https://culturedcode.com/things/blog/2025/09/things-for-os-26/ (Accessed: 2026-12-09).
17. Structured. (2025, April 30). Planning for Neurodivergent Needs. *Structured Blog*. URL: https://structured.app/blog/neurodivergent-month (Accessed: 2026-12-09).
18. Apple Inc. Human Interface Guidelines: Typography. URL: https://developer.apple.com/design/human-interface-guidelines/typography (Accessed: 2026-12-09).
19. British Dyslexia Association. (2023). *Dyslexia Style Guide 2023*. URL: https://www.bdadyslexia.org.uk/resources and https://www.bumc.bu.edu/jmedday/files/2025/05/Dyslexia-Style-Guide-2023-BDA-Style-Guide-2023.pdf (Accessed: 2026-12-09).
20. Rello, L., & Baeza-Yates, R. A. (2017). How to present more readable text for people with dyslexia. *Universal Access in the Information Society*, 16(1), 29-49. DOI: `10.1007/s10209-015-0438-8`. URL: https://link.springer.com/article/10.1007/s10209-015-0438-8 (Accessed: 2026-12-09).
21. Piepenbrock, C., Mayr, S., & Buchner, A. (2014). Positive display polarity is particularly advantageous for small character sizes: Implications for display design. *Human Factors*, 56(5), 942-951. DOI: `10.1177/0018720813515509`. URL: https://scite.ai/reports/positive-display-polarity-is-particularly-lkvLJa (Accessed: 2026-12-09).
22. Dobres, J., Chahine, N., & Reimer, B. (2017). Effects of ambient illumination, contrast polarity, and letter size on text legibility under glance-like reading. *Applied Ergonomics*, 60, 68-73. DOI: `10.1016/j.apergo.2016.11.001`. URL: https://www.sciencedirect.com/science/article/pii/S0003687016302459 (Accessed: 2026-12-09).
23. W3C. Understanding WCAG 2.2 SC 1.4.12 Text Spacing (Level AA). URL: https://www.w3.org/WAI/WCAG22/Understanding/text-spacing.html (Accessed: 2026-12-09).
24. Dyson, M. C. (2004). How physical text layout affects reading from screen. *Behaviour & Information Technology*, 23(6), 377-393. URL: https://www.scilit.com/publications/a3bbfb621c6b00ab160e84f1da22adea (Accessed: 2026-12-09).
25. W3C. Understanding WCAG 2.2 SC 1.4.3 Contrast (Minimum) (Level AA). URL: https://www.w3.org/WAI/WCAG22/Understanding/contrast-minimum.html (Accessed: 2026-12-09).
26. W3C. Understanding WCAG 2.2 SC 1.4.11 Non-text Contrast (Level AA). URL: https://www.w3.org/WAI/WCAG22/Understanding/non-text-contrast.html (Accessed: 2026-12-09).
27. Apple Inc. Human Interface Guidelines: Dark Mode. URL: https://developer.apple.com/design/human-interface-guidelines/dark-mode (Accessed: 2026-12-09).
28. Piepenbrock, C., Mayr, S., Mund, I., & Buchner, A. (2013). Positive display polarity is advantageous for both younger and older adults. *Ergonomics*, 56(7), 1116-1124. DOI: `10.1080/00140139.2013.790485`; and Piepenbrock, C., Mayr, S., & Buchner, A. (2014). Smaller pupil size and better proofreading performance with positive than with negative polarity displays. *Ergonomics*, 57(11), 1670-1677. URL: https://europepmc.org/article/MED/25135324 (Accessed: 2026-12-09).
29. Bauer, D., & Cavonius, C. R. (1980). Improving the legibility of visual display units through contrast reversal. In *Ergonomic Aspects of Visual Display Terminals* (pp. 137-142). London: Taylor & Francis (cited in secondary technical review: https://tatham.blog/2008/10/13/why-light-text-on-dark-background-is-a-bad-idea/, Accessed: 2026-12-09).
30. Budiu, R. (2020, February 2). Dark Mode vs. Light Mode: Which Is Better? *Nielsen Norman Group*. URL: https://www.nngroup.com/articles/dark-mode/ (Accessed: 2026-12-09).
31. Linear. (2024, March 28). How we redesigned the Linear UI (part II). URL: https://linear.app/now/how-we-redesigned-the-linear-ui (Accessed: 2026-12-09).
32. Apple Inc. SwiftUI Documentation: `monospacedDigit()`. URL: https://developer.apple.com/documentation/swiftui/text/monospaceddigit%28%29 (Accessed: 2026-12-09).
33. Shiny Frog. (2023, August). Meet Bear Sans, the new (type)face of Bear. *Bear Blog*. URL: https://blog.bear.app/2023/08/learn-about-our-new-custom-font-bear-sans/ (Accessed: 2026-12-09).
34. Apple Inc. Human Interface Guidelines: Lists and tables. URL: https://developer.apple.com/design/human-interface-guidelines/lists-and-tables (Accessed: 2026-12-09).
35. Tractinsky, N., Katz, A. S., & Ikar, D. (2000). What is beautiful is usable. *Interacting with Computers*, 13(2), 127-145. URL: https://www.sciencedirect.com/science/article/pii/S095354380000031X (Accessed: 2026-12-09).
36. Tuch, A. N., Presslaber, E. E., Stöcklin, M., Opwis, K., & Bargas-Avila, J. A. (2012). The role of visual complexity and prototypicality regarding first impression of websites: Working towards understanding aesthetic judgments. *International Journal of Human-Computer Studies*, 70(11), 794-811. URL: https://www.sciencedirect.com/science/article/abs/pii/S1071581912001127 (Accessed: 2026-12-09).
37. Tuch, A. N., Bargas-Avila, J. A., Opwis, K., & Wilhelm, F. H. (2009). Visual complexity of websites: Effects on users' experience, physiology, performance, and memory. *International Journal of Human-Computer Studies*, 67(9), 703-715. URL: https://www.sciencedirect.com/science/article/abs/pii/S107158190900055X (Accessed: 2026-12-09).
38. Valdez, P., & Mehrabian, A. (1994). Effects of color on emotions. *Journal of Experimental Psychology: General*, 123(4), 394-409. URL: https://scispace.com/papers/effects-of-color-on-emotions-1sbfz7yi0z (Accessed: 2026-12-09).
39. Apple Inc. Human Interface Guidelines: Materials. URL: https://developer.apple.com/design/human-interface-guidelines/materials (Accessed: 2026-12-09).
40. Apple Inc. Human Interface Guidelines: Color. URL: https://developer.apple.com/design/human-interface-guidelines/color (Accessed: 2026-12-09).
41. Tiimo. About: Redesigning Productivity. URL: https://www.tiimoapp.com/about (Accessed: 2026-12-09).
42. Tiimo. Newsroom: 2024 Apple Design Award Finalist in Inclusivity. URL: https://www.tiimoapp.com/newsroom (Accessed: 2026-12-09).
43. Nielsen, J. (2006, December 3). Progressive Disclosure. *Nielsen Norman Group*. URL: https://www.nngroup.com/articles/progressive-disclosure/ (Accessed: 2026-12-09).
44. Apple Inc. Human Interface Guidelines: Search fields. URL: https://developer.apple.com/design/human-interface-guidelines/search-fields (Accessed: 2026-12-09).
45. Apple Inc. Human Interface Guidelines: Searching. URL: https://developer.apple.com/design/human-interface-guidelines/searching (Accessed: 2026-12-09).
46. Apple Inc. Human Interface Guidelines: Popovers. URL: https://developer.apple.com/design/human-interface-guidelines/popovers (Accessed: 2026-12-09).
47. Apple Inc. Human Interface Guidelines: Accessibility. URL: https://developer.apple.com/design/human-interface-guidelines/accessibility (Accessed: 2026-12-09).
48. W3C. Understanding WCAG 2.2 SC 2.5.8 Target Size (Minimum) (Level AA). URL: https://www.w3.org/WAI/WCAG22/Understanding/target-size-minimum.html (Accessed: 2026-12-09).
49. W3C Cognitive and Learning Disabilities Accessibility Task Force (COGA). Making Content Usable for People with Cognitive and Learning Disabilities: Summary. URL: https://www.w3.org/TR/coga-usable/summary.html (Accessed: 2026-12-09).
50. Spiel, K., Hornecker, E., Williams, R. M., & Good, J. (2022). ADHD and Technology Research: Investigated by Neurodivergent Readers. *Proceedings of the 2022 CHI Conference on Human Factors in Computing Systems (CHI '22)*. DOI: `10.1145/3491102.3517592`. URL: https://dl.acm.org/doi/fullHtml/10.1145/3491102.3517592 (Accessed: 2026-12-09).
51. Stefanidi, E., Schöning, J., Feger, S. S., Marshall, P., Rogers, Y., & Niess, J. (2022). Designing for Care Ecosystems: A Literature Review of Technologies for Children with ADHD. *Interaction Design and Children (IDC '22)*. URL: https://www.researchgate.net/profile/Johannes-Schoening/publication/360784017_Designing_for_Care_Ecosystems_a_Literature_Review_of_Technologies_for_Children_with_ADHD/links/629a592b55273755ebcf4009/Designing-for-Care-Ecosystems-a-Literature-Review-of-Technologies-for-Children-with-ADHD.pdf (Accessed: 2026-12-09).
52. Apple Inc. Human Interface Guidelines: Writing. URL: https://developer.apple.com/design/human-interface-guidelines/writing (Accessed: 2026-12-09).
53. Kaplan, K. (2021, September 19). Designing Empty States in Complex Applications: 3 Guidelines. *Nielsen Norman Group*. URL: https://www.nngroup.com/articles/empty-state-interface-design/ (Accessed: 2026-12-09).
54. Sherwin, K. (2014, October 26). Progress Indicators Make a Slow System Less Insufferable. *Nielsen Norman Group*. URL: https://www.nngroup.com/articles/progress-indicators/ (Accessed: 2026-12-09).
55. Apple Inc. Human Interface Guidelines: Progress indicators. URL: https://developer.apple.com/design/human-interface-guidelines/progress-indicators (Accessed: 2026-12-09).
56. Zentall, S. S., & Zentall, T. R. (1983). Optimal stimulation: A model of disordered activity and performance in normal and deviant children. *Psychological Bulletin*, 94(3), 446-471. DOI: `10.1037/0033-2909.94.3.446`. URL: https://psycnet.apa.org/doi/10.1037/0033-2909.94.3.446 (Accessed: 2026-12-09).
57. Panagiotidi, M., Overton, P. G., & Stafford, T. (2018). The relationship between ADHD traits and sensory sensitivity in the general population. *Comprehensive Psychiatry*, 80, 179-185. URL: https://www.sciencedirect.com/science/article/pii/S0010440X17302365 (Accessed: 2026-12-09).
58. Panagiotidi, M., Overton, P. G., & Stafford, T. (2020). The relationship between sensory processing sensitivity and attention deficit hyperactivity disorder traits: A spectrum approach. *Psychiatry Research*, 293, 113477. URL: https://www.sciencedirect.com/science/article/pii/S0165178120331383 (Accessed: 2026-12-09).
59. Aleman, A. C., Wang, M., & Schaeffel, F. (2018). Reading and myopia: Contrast polarity matters. *Scientific Reports*, 8, 10840. DOI: `10.1038/s41598-018-28904-x` (cited via NN/g review [30], Accessed: 2026-12-09).

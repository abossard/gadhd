#!/usr/bin/env python3
"""Build the README illustrations with python3 -I _tools/readme_assets.py."""

import re
from html import escape
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ACCENT = "#d4b5ff"
MUTED = "#c6bbd9"
BORDER = "#70558c"


def document(width, height, title, description, body):
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}"
    viewBox="0 0 {width} {height}" role="img" aria-labelledby="title description">
  <!-- Regenerate with python3 -I _tools/readme_assets.py. -->
  <title id="title">{escape(title)}</title>
  <desc id="description">{escape(description)}</desc>
  <defs>
    <linearGradient id="background" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#1b1234"/>
      <stop offset="50%" stop-color="#633493"/>
      <stop offset="100%" stop-color="#192e57"/>
    </linearGradient>
    <linearGradient id="surface" x1="0%" y1="0%" x2="100%" y2="100%">
      <stop offset="0%" stop-color="#302047"/>
      <stop offset="100%" stop-color="#1c1c37"/>
    </linearGradient>
  </defs>
  <style>
    text {{ font-family: "Segoe UI", -apple-system, BlinkMacSystemFont, Arial, sans-serif; fill: #f3f6fb; }}
    .muted {{ fill: {MUTED}; }}
    .accent {{ fill: {ACCENT}; }}
  </style>
  <rect width="{width}" height="{height}" rx="20" fill="url(#background)"/>
{body}
</svg>
"""


def banner():
    return document(
        1280,
        512,
        "GADHD: choose one item from your assigned work",
        "GADHD is a native macOS app for GitHub work, Azure DevOps work, and personal ideas. "
        "The stream shows active work first, then new human activity and recent work. "
        "Work history stays on your Mac. "
        "The items are examples. This illustration is not a screenshot.",
        f"""  <text x="64" y="88" class="accent" font-size="20">GitHub + Azure DevOps + ideas</text>
  <text x="64" y="188" font-size="48" font-weight="650">See your assigned work.</text>
  <text x="64" y="252" font-size="48" font-weight="650">Choose one item.</text>
  <text x="64" y="324" class="muted" font-size="22">Active work stays at the top.</text>
  <text x="64" y="360" class="muted" font-size="22">Replies and recent work appear next.</text>
  <path d="M64 424h40" stroke="{ACCENT}" stroke-width="3"/>
  <text x="64" y="464" class="muted" font-size="17">Your work history stays on your Mac.</text>

  <rect x="688" y="56" width="528" height="400" rx="16" fill="url(#surface)" stroke="{BORDER}"/>
  <text x="712" y="96" font-size="21" font-weight="600">Your stream</text>
  <text x="1192" y="94" class="muted" font-size="14" text-anchor="end">Illustration</text>
  <path d="M712 116h480" stroke="{BORDER}"/>

  <path d="M716 140v64" stroke="{ACCENT}" stroke-width="3" stroke-linecap="round"/>
  <text x="736" y="152" class="accent" font-size="15">Acting</text>
  <text x="736" y="180" font-size="22" font-weight="600">Fix the sign-in flow</text>
  <text x="736" y="204" class="muted" font-size="16">GitHub issue</text>
  <path d="M736 224h456" stroke="{BORDER}"/>

  <circle cx="716" cy="248" r="4" fill="#f5a855"/>
  <text x="736" y="248" font-size="15" style="fill:#f5a855">New activity</text>
  <text x="736" y="276" font-size="22" font-weight="600">Review the access policy</text>
  <text x="736" y="300" class="muted" font-size="16">Azure DevOps pull request</text>
  <path d="M736 320h456" stroke="{BORDER}"/>

  <circle cx="716" cy="344" r="4" fill="#58c7d6"/>
  <text x="736" y="344" font-size="15" style="fill:#58c7d6">Recent work</text>
  <text x="736" y="372" font-size="22" font-weight="600">Write the release notes</text>
  <text x="736" y="396" class="muted" font-size="16">Personal idea</text>
  <text x="712" y="488" class="muted" font-size="16">Items without activity appear farther down.</text>""",
    )


def design_matrix():
    design = (ROOT / "stages/01_design/output/design.md").read_text(encoding="utf-8")
    section = design.split("## Design matrix\n", 1)[1].split("\n## ", 1)[0]
    rows = [
        [cell.strip() for cell in line.strip("|").split("|")]
        for line in section.splitlines()
        if re.match(r"\| FR[0-9]+ \|", line)
    ]
    if [row[0] for row in rows] != ["FR1", "FR2", "FR3", "FR4"] or any(
        len(row) != 5 or any(cell not in ("X", "0") for cell in row[1:])
        for row in rows
    ):
        raise ValueError("The illustration requires the four-part design matrix.")

    parts = [
        '<text x="48" y="56" font-size="28" font-weight="600">How each part affects the result</text>',
        '<text x="48" y="90" class="muted" font-size="18">'
        "Read from left to right. Later parts do not change earlier goals.</text>",
    ]
    columns = ["Source intake", "Fetch schedule", "Local filters", "Attention order"]
    for column, label in enumerate(columns):
        x = 570 + column * 160
        parts.append(
            f'<text x="{x}" y="144" class="accent" font-size="18" '
            f'text-anchor="middle">{column + 1}. {escape(label)}</text>'
        )

    labels = [
        "Add new providers",
        "Read large collections",
        "Filter cached work",
        "Show active work and recent activity",
    ]
    for row_index, (row, label) in enumerate(zip(rows, labels)):
        y = 204 + row_index * 56
        parts.append(f'<path d="M48 {y - 28}h1104" stroke="{BORDER}"/>')
        parts.append(f'<text x="48" y="{y + 7}" font-size="20">{escape(label)}</text>')
        for column, effect in enumerate(row[1:]):
            radius, color = (9, ACCENT) if effect == "X" else (3, MUTED)
            parts.append(
                f'<circle cx="{570 + column * 160}" cy="{y}" r="{radius}" '
                f'fill="{color}" data-fr="{row[0]}" data-dp="DP{column + 1}" '
                f'data-effect="{effect}"/>'
            )
    parts.extend(
        [
            f'<path d="M48 400h1104" stroke="{BORDER}"/>',
            f'<circle cx="56" cy="434" r="6" fill="{ACCENT}"/>',
            '<text x="72" y="440" class="muted" font-size="16">Can change the result</text>',
            f'<circle cx="324" cy="434" r="3" fill="{MUTED}"/>',
            '<text x="340" y="440" class="muted" font-size="16">Does not change the result</text>',
        ]
    )
    return document(
        1200,
        472,
        "Design matrix for the four parts of GADHD",
        "Rows show goals. Columns show source intake, fetching, local filters, and attention. "
        "Large purple dots mean that a part can change a result. "
        "Large dots appear only on or below the diagonal. "
        "Later parts do not change earlier goals.",
        "\n".join(f"  {part}" for part in parts),
    )


def main():
    assets = {"banner.svg": banner(), "design-matrix.svg": design_matrix()}
    directory = ROOT / "docs/assets"
    directory.mkdir(parents=True, exist_ok=True)
    for name, content in assets.items():
        path = directory / name
        path.write_text(content, encoding="utf-8")
        print(f"Wrote {path.relative_to(ROOT)}")


if __name__ == "__main__":
    main()

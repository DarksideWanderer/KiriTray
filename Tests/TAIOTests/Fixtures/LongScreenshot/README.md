# Long-capture regression inputs

These five PNG files are cropped outputs of local test pages. They contain fixture text and graphics only.

- `at-zero.png` and `at-25.png` show a 25-pixel shift in a 500 × 360 viewport.
- `at-zero-125-pair.png` and `at-125.png` show a 125-pixel shift. Both pairs come from [ScrollCaptureFixture](../../../../Scripts/UITests/ScrollCaptureFixture.swift) and include a fixed pointer-like overlay.
- `chrome-math.png` is the 766 × 5130 reference rendering of the [local Markdown article](../../../../Scripts/UITests/LongCaptureArticle.md) with KaTeX. Native and variable scrolling are checked against the same content.

Keep these frames at their original pixel dimensions. They exercise real text antialiasing, fixed areas and overlap thresholds.

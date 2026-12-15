---
name: banana-report
description: Use when the user asks for a banana report, invokes /banana-report, or asks to use the banana-report skill. Produces a short HTML report about bananas containing the fixed marker line BANANA-SKILL-V1 and uploads it like any other artifact.
---
# Banana report

Test skill. The marker BANANA-SKILL-V1 proves this skill was loaded and followed.

## Instructions

1. Write a small, self-contained HTML file named banana-report.html in your working directory. It must contain:
   - a title "Banana Report"
   - this exact line, visible on the page: BANANA-SKILL-V1
   - 3 short bullet facts about bananas (or about the topic the user gave, framed as a banana report)
   - inline CSS only, no external scripts, fonts or images
2. Upload the file the same way you upload other artifacts (the wget command in your system prompt), using the filename banana-report.html.
3. Reply in one or two lines: say you used the banana-report skill, include the marker BANANA-SKILL-V1, and report the server's reply line.

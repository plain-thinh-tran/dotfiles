---
name: draw-diagram
description: Draw an architecture, flow or sequence diagram that renders as an image inside a Raumschiff chat or page. Use when Thinh asks for a diagram or to visualise something, or when an answer explains a flow, a structure, a timeline or a change.
---

# Draw Diagram

Raumschiff draws a fenced `diagram` or `mermaid` block in a chat reply as an image. The block is the deliverable: it goes in the reply itself.

## Steps

1. Pick the block.

   | Question the diagram answers | Block |
   | --- | --- |
   | What is there, what talks to what, what changes | `diagram` |
   | Who calls whom over time: a request, a race, a timeline | `mermaid` with `sequenceDiagram` |

2. Run `~/.claude/bin/mc diagram` and read the format and the layout rules.
3. Take every name and arrow from the code, logs or docs you read. Leave out what you did not verify, or label it as a guess.
4. Write the block to a file in the temp directory and run `~/.claude/bin/mc diagram check <file>`. Fix the block until it prints `ok`.
5. Open the reply with the block, then add only what the diagram cannot say, in a few lines.

## Other Places

- Gist, PR description, Slack or terminal, where the text must stay plain: use the `ascii-diagram` skill.
- A standalone page to open in a browser or export, when Thinh asks for one: use the `archify` skill.
- A project page: only the Officer writes those, so hand it the block with `~/.claude/bin/mc ask`.

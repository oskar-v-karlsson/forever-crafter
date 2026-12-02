# wow-professions.com/forever levelling guides (baseline only)
Fetched 2026-11-21 with curl from https://www.wow-professions.com/forever/<prof>-leveling-guide
(alchemy, blacksmithing, cooking, enchanting, engineering, first-aid, leatherworking, tailoring).
- html/*.html: the raw pages (sha256 recorded per guide in the JSON)
- parse.py: turns the pages into guides_2026-11-21.json
- guides_2026-11-21.json: {prof: {url, sha256, fetched, steps:[{frm,to,count,kind:"spell",id,name,reagents,alt,section}]}}
  * steps sharing a frm/to range are alternatives ("one of these"); alt=true marks an explicit "X or Y"
  * count = the guide's suggested crafts; reagents = the guide's text, informational only
  * 197 steps, ranges cover 1-300 with no gaps for all 8 guides
Cross-check against Recipes.lua (origin/main v0.2.0): every spell id matches by name, except 15 Enchanting
enchant spells that are absent from Recipes.lua (no item output):
7418 7420 7426 7428 7457 7771 7793 7863 13501 13637 13661 13746 13815 13939 20017

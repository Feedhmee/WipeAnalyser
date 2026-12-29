Wipe Analyser
Shows every raid pull in your logs, wipes and kills: who died, when, to what, and who failed a mechanic.

INSTALL
1. Put the WipeAnalyser folder in World of Warcraft\_retail_\Interface\AddOns
2. Open WipeAnalyser\Updater there and double-click Update.bat.
   It uses the Warcraft Logs key that Devourer Compare already saved. Without one, it asks for it.
3. Restart WoW once, then type /wipes
After later raids: run Update.bat, then click Load new logs in the window.
To get new logs every day by itself, double-click AutoUpdate.bat once. Run it again to turn it off.

GOOD TO KNOW
- Hold the mouse over a mechanic's name to see the game's own tooltip.
- A mistake is a hit by a mechanic on the list in Updater\Mechanics.json. The list comes from boss guides.
- Avoidable deaths and mistakes come first. Deaths to other damage are listed below them.
- After 5 deaths a wipe counts as lost, so later mistakes and deaths aren't held against anyone.
- It keeps the last 5 raid nights. A night counts until 6:00 in the morning.
- Settings are in %LOCALAPPDATA%\WipeAnalyser\config.json: RaidNights (5), Days to look back (60), WipeCutoff (5) and CharacterId.
- Private logs can't be read.

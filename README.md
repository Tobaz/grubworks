<p align="center">
  <img src="Icon.png" alt="Grubworks" width="128">
</p>

<h1 align="center">Grubworks</h1>

<p align="center">Make gold with your professions in <b>World of Warcraft: Forever</b>.</p>

Grubworks uses your Auctionator scans to show which crafts make a profit, what the materials cost and how quickly things sell. Then
it helps you buy the materials, craft everything in the right order and keep track of what you earned, across all your characters.

<!-- Screenshots: add images to the repository and link them here, for example:
![Crafts tab](screenshots/crafts.png)
-->

## Features

**Find what to craft**
- Cost, profit and profit % for every recipe you know, sold on the auction house or to a vendor, whichever pays more
- Sell speed, from your own sales or estimated from your scans
- A suggested number to craft, based on sales, your gold and how material prices climb
- Recipes you don't know yet, where to get them and how many crafts it takes to pay them off

**Plan and craft**
- One crafting queue shared by all your characters, grouped by who can craft what
- Works out the components to craft first, and what is still to buy
- **Craft Next** goes through the queue in the right order
- A cooldown tracker for transmutes, Mooncloth and similar crafts on every character

**Get the materials**
- Searches for everything the queue needs in Auctionator's Shopping tab, in one go
- Marks the nearest vendors on your map, and buys what you need from them after you confirm
- Shows materials that are cheaper than usual
- Attaches the right materials to a letter for the character that needs them; you click Send

**Keep track**
- Who has what: bags, bank, mailbox and auction house, on every character
- A ledger of what your crafts really earned
- Purchase and sale history for materials, and a price ticker for the items you follow

All in windows that look like they belong in the game. Goblin voice lines included, and optional.

## Requirements

- World of Warcraft: Forever
- [Auctionator](https://www.curseforge.com/wow/addons/auctionator), which provides the prices

## Installation

1. Download Grubworks and unzip it.
2. Put the folder in `World of Warcraft\_forever_\Interface\AddOns\`. It must be named exactly `Grubworks`, so rename it if your
   download is called something like `Grubworks-main`.
3. Install Auctionator if you don't have it yet.
4. Fully restart the game.

## Getting started

1. Open the auction house and run a full scan in Auctionator.
2. Open each of your professions once, on every character that crafts.
3. Type `/grub`. You can also use the minimap button, or the Grubworks tab on the auction house and profession windows.
4. Pick a recipe, click **Add to Queue**, and follow the **Crafting Queue** tab from there.

Scan again every day or so. Usual prices and sell speed get better with each scan.

**Crafting from a bank character?** Turn on **Filter > Show other characters' recipes** on the Crafts tab.

## Commands

| Command | What it does |
| --- | --- |
| `/grub` | Opens or closes the window |
| `/grub mini` | Opens or closes the small window with your queue and shopping list |
| `/grub guide` | Shows the getting started guide again |
| `/grub minimap` | Shows or hides the minimap button |
| `/grub reset` | Puts the window and tabs back in their default places |
| `/grub forget Name` | Stops counting a deleted or renamed character |

## Good to know

- Profit takes off the 5% auction house cut, but not the deposit, since you get that back when an item sells. You can include it
  under **Filter > Auction deposit in profit**.
- Prices are only as good as your last scan. A `~` marks an estimate, and a `+` means a price is missing or not enough is listed.
- Each realm is kept separate. Characters on one realm never see stock or sales from another.
- A character's bags, recipes and cooldowns are read when you play it, and its bank when you open it.

The [manual](MANUAL.md) explains every tab, column and option.

## Reporting a problem

Please include:
- the Grubworks version, shown in the game's addon list
- what you did, what you expected and what happened instead
- a screenshot, and the error text if there was one ([BugSack](https://www.curseforge.com/wow/addons/bugsack) helps to catch it)

## License and credits

Grubworks is distributed under the [GNU General Public License v3.0](Licenses/LICENSE-GPL.txt), because it includes data under that
license. Keep the `Licenses` folder with the addon if you share it.

- Vendor locations, recipe data and recipe sources (`VendorData.lua`, `RecipeData.lua` and `SourceData.lua`) are extracts of
  [ForeverDB](https://github.com/foreverfraddons/forever-db), which combines QuestieDB, VMaNGOS, cMaNGOS, AllTheThings, pfQuest and
  in-game recordings. The full list is in [LICENSE-DATA.txt](Licenses/LICENSE-DATA.txt).
- Prices come from [Auctionator](https://www.curseforge.com/wow/addons/auctionator).

World of Warcraft is a trademark of Blizzard Entertainment. Grubworks is not affiliated with or endorsed by Blizzard Entertainment.

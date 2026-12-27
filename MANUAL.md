# Grubworks manual

Everything the addon does, in detail. For a quick overview, see [README.md](README.md).

## Install
Copy the `Grubworks` folder into `World of Warcraft\_forever_\Interface\AddOns\`, then fully restart the game.
Auctionator is required.

## First use
1. Run an Auctionator full scan at the auction house.
2. Open each of your professions once, so the recipes can be read.
3. Type `/grub`, or use the Grubworks tab on the Professions or Auction House window.

The window shows these steps as well. Skip them there, or type `/grub guide` to see them again.

## Tabs
- **Crafts**: every recipe you know, with what it costs and earns. Profit is for wherever it brings the most, the auction house
  (after the 5% cut) or a vendor. A coin next to the name means that only the vendor's price makes it profitable. **Filter >
  Minimum profit** can leave out the rest.
  An exclamation mark means the price is doubtful or the recipe has a cooldown. Hover over either mark for the reason.
  A gold edge and a number like `x5` mean that many are already in your crafting queue.
- **New Recipes**: recipes you do not know yet, and where to get them.
- **Materials**: what crafting materials cost now compared with usual.
- **Crafting Queue**: what you plan to craft, shared by all your characters.
- **Cooldowns**: transmutes, Mooncloth and other crafts with a cooldown.
- **Ledger**: what your crafts really earned.

## Crafting with several characters
To plan crafts from a bank character, turn on **Filter > Show other characters' recipes** on the Crafts tab. Their recipes join the
list, with a **Crafter** column, and can be queued like your own. Costs assume the components that crafter can make. Each character
remembers this setting, and it is off until you turn it on. A character's recipes appear once it has opened its professions with
the addon enabled.

The queue is split by character whenever something in it has to be crafted by another one. This character comes first and gets all
it can craft. For the others, the status goes by what was in their bags when you last played them. Items can be dragged around
within one character's part.

### Mailing materials
When you open a mailbox with something in your bags that another character needs for its part of the queue, a **Mail to ...** button
appears below the mail window. It fills in the full name and attaches the right amounts, splitting a stack if needed; you click **Send**
yourself. What this character needs stays in your bags, and what the other one already has is not sent again. Hover over the button
to see what would go to whom.

Characters are shown by first name, and by full name where two of yours share a first name. Turn on **Filter > Show full character
names** to always see both. A character's surname is read when you log in to it.

## The Grubworks tab
The auction house and profession windows have a Grubworks tab on the right. It looks for a free place if another addon has a tab
there. Drag it to put it somewhere else, and right-click it to let it choose again.

## Cooldowns
Every craft with a cooldown on any of your characters, when it is ready again and what it would earn. Transmutes share a cooldown,
so each alchemist has one line for them, with the transmute that earns the most; right-click to pick another. Click a line to add
one to the queue, or use **Queue All Ready** for everything that is ready and profitable. A character's cooldowns are read when you
log in to it, so new ones say "Unknown" until then. Grubworks also says in chat what is ready; turn that off on the tab.

## Realms
Each realm is kept apart: characters, stock, the queue, sales, trades and the Ledger. Settings and favorites are shared.

## On Hand
Shows how many of the finished item you have and who has them. `3 You +5` means three on this character and five on others.
Hover over a row for every character, split into bags and bank. Each character appears after logging in once with the addon
enabled, and its bank after you open the bank on it once. Finished items on the auction house or in the mailbox
are counted as well; `(AH)` means all of them are listed. Open the auction house once on each selling character to pick up its
current auctions. A sale is taken off the count when the game announces it, when the auction list shows it, or when the
"Auction successful" letter arrives. Equipped items are not counted, and materials only count bags and bank.

## Small window
Click the shrink button next to the window's close button for a small window you can leave open while you run around. Its tabs
switch between two views:
- **Queue**: the components to craft first and then the queue, with how many are ready. Click one to craft it, or use **Craft Next**.
- **Materials**: everything the queue needs as have/need, by where to get it. An asterisk means that some of what you have is not in
  your bags. The button searches for what is still to buy, or saves a shopping list when you are not at the auction house. Click a
  vendor to mark it on your map.

The expand button goes back to the full window. `/grub mini` opens and closes it too. It comes back after a reload or login if it
was open, and Escape does not close it.

## New Recipes
Recipes from your own professions that this character does not know yet, with what they would earn, so you can see which are worth
chasing. **Skill** is the level you need, in red if yours is too low. **Recipe Cost** is the cheapest price known: a trainer, a
vendor, or the median of the lowest auction price of each of the last 14 days. That is only as good as your scans; the panel says
how many days it was seen.

Select a recipe for every known way to get it, and how many crafts it takes to pay for itself. Click a trainer, vendor, quest giver
or creature to mark it on your map (click again to remove the mark), or the auction house line to search for it. Ways only the
other faction can use are gray. The locations come from bundled data, so some are missing or out of date.

## Materials
Crafting materials and what they cost now, to find deals. **Value** is the 14-day median of the lowest price, and **vs Value** how
far the price is below (green) or above it (red). A `~` means there are fewer than three days of scans to go on. Hover over a
column title for what it means.

A material counts as a deal at 15% or more below its value, which you can change in the filter. Deals get a faint green row, and
**Only show deals** leaves out the rest. Never a deal, however cheap: anything not seen on the auction house for more than a day,
and anything a vendor sells for less.

It shows materials for your own professions, or for all of them on a character without a primary crafting profession. Use the side
tabs or **Filter > Used by** to pick others; shift-click the side tabs to pick several.

**Used In** counts the recipes you know that use the material, and **Best Profit** is the most profitable of them. Hover over a
row for the list. Materials that bind when picked up are left out.

Click a row at the auction house to search for that material in Auctionator's Shopping tab. Anywhere else, a click opens the row:
who has it, every recipe of yours that uses it, and what each earns. The small plus does that everywhere. Click a recipe there to
open it on **Crafts**. The star in the panel, or a right-click, makes a material a favorite, which keeps it at the top. These are
separate from your favorite crafts.

## Purchases and sales
What you buy on the auction house is remembered with its price, on all characters, from version 0.29.0 on. Sales come from the
letters in your mailbox. Select a material on the **Materials** tab to see both by day, with the profit from its sales.

**Paid** is the average price of the ones you still have, counting the last ones you bought first. The ticker can compare with it
too: right-click an item there and pick **Compare with > Purchase price**. A price you set yourself with **Set purchase price** is
used instead. When you sold more than it saw you buy, for example because you also play on another computer, all of it is taken to
have cost the average, and the profit is marked with `~`. Not recorded: auctions won with a bid, things bought from vendors, by trade or by COD, and purchases made while the
addon was off. After 90 days, days are added together.

## Price ticker
Scrolls along the bottom of the window with the auction price of the items you follow, and how much each changed since the scan day
before: green is up, red is down. It starts with Copper Ore, Peacebloom and Strange Dust. It stops while your mouse is on it, and
hovering over an item shows its 14-day median and how many are listed. Click an item to search for it at the auction house.

To add items, drag them onto it from your bags, right-click it and pick **Add an item...**, or right-click a recipe in a list.
Right-click an item on it and pick **Compare with** to choose what its price is compared with: the last day's price, the 14-day
median, the 21-day average, or your own purchase price. 21 days is as long as Auctionator keeps prices by default.

Bought a lot of something to resell? Use **Set purchase price** (for one of them). The ticker then shows what you paid and what you
would make by selling now, after the 5% cut: green is a profit, red is a loss. Hover over it for the price to sell above, and the
profit on everything you have.

Right-click an item on it to remove it, to stop the scrolling, to turn off the ad breaks, or to hide the ticker. **Filter > Show price ticker** brings it back.

## Favorites, Sold and columns
Click the star in the panel on the right, or right-click a recipe, to make it a favorite. Favorites stay at the top of the list,
however it is sorted. They still have to pass the filters.

**Sold** is how many you sold in the last 30 days, on all characters: green if you made money on them, red if you lost some.

Choose which columns to show under **Filter > Columns**.

## Sorting by two columns
Click a column to sort by it, and right-click another to sort by that one second. Its arrow is fainter. Right-click it again to
reverse it, and once more to turn it off. Your sorting is remembered.

When the first column is an amount or a percentage, values that are close together count as equal, or the second column would
never matter. So **Profit** with **Sell Speed** second puts fast sellers first among recipes with a similar profit. For all fast
sellers at the top, click **Sell Speed** and right-click **Profit**.

## Item tooltips
Hovering over a crafting material anywhere in the game shows how many you have: `On hand: 12 (+30 on alts)`. Hold Shift, Alt or
Ctrl over any item to see which character has it and where: bags, bank, auction house or mail. Turn both off with
**Filter > Show stock on item tooltips**.

Anything a profession can make also shows its crafting cost, even if you do not know the recipe. Patterns, plans and other
recipes show what the item they teach costs to make and what it would earn. Hold Shift, Alt or Ctrl for the price of each
material and the profit on the auction house and from a vendor. Turn it off with **Filter > Show crafting cost on item
tooltips**.

Costs are for one item at the cheapest prices, with the 5% cut taken off auction profit. Recipes you have not seen in a
profession window come from bundled data, which does not say how many a craft makes; where that could matter the tooltip says
"if one craft makes 1".

## Can Make
How many crafts your stocked materials cover. `4 +2` means four with this character's materials and two more if you pooled
your alts' materials. `Some` means you have part of what is needed. Hover over a row for each material and who has it.
Only the recipe's direct materials count: ore does not count towards a recipe that needs bars.

## Profit %
Profit as a percentage of what the materials cost. 100% means you double your money.

## Make (suggested crafts)
How many to craft now. It is the smallest of:
- what sells in 3 days, minus what you already have in stock or listed on any character. With only market estimates to go on, it
  counts on a quarter of what the whole market seems to sell. With no sell speed at all it suggests one, as a test;
- what you can afford: materials in your bags and bank, plus half of the gold you are carrying;
- how many materials are listed;
- how fast material prices climb. It stops when one more craft would earn less than half of what the first one does, because
  the cheap materials have run out by then.

Hover over a row to see which of these set the number. Change the days and the spending limit, or set a maximum amount, in
the **Filter** menu. The limit is per recipe, not for the whole queue. Selecting a recipe fills in the suggestion.

## Material prices for big batches
The **Materials**, **Profit** and **Profit %** columns are for one craft at the cheapest price. **Still to buy**, **Profit for
all** and the suggested number work out the whole batch, dearer listings included.

Auctionator's normal scan only records the cheapest price and how many are listed. Click **Check Prices** at the auction house to
look up how many are listed at each price. Shift-click it to do every recipe in the list, about a second per material. Any
material you open while shopping is remembered too, for a day.

Until a material is checked, the addon guesses that prices climb steadily, so that buying everything listed costs twice the
cheapest price each. Numbers that rest on a guess, or on prices older than two hours, start with `~`. A `+` means that not
enough is listed, or a price is unknown.

## Ledger
What your crafts really earned, from the letters in your mailbox and sales to vendors, on all your characters. It starts
counting when version 0.14.0 is installed.
- **Income** is what the buyer paid minus the auction house cut.
- **Materials** is what the materials were worth on the day you crafted the item, also if you gathered them yourself. A `~` means
  the craft was not recorded, so today's price is used.
- **Deposits** are those of auctions that ended without a sale. The rest come back.

Open the mailbox before another addon or a click opens the letters: letters that were already read are skipped. After 90 days,
days are added together.

## Sell speed
- `Fast`, `Moderate`, `Slow` come from your own auction letters over 30 days (at least 3 results).
- `~Fast` and so on are estimates from how listing counts change between scans on at least 3 days.
  Scans cannot tell a sale from a cancelled or expired auction.

## Good to know
- Auction profit takes off the 5% cut but not the deposit, which the game returns when an item sells. To take one off anyway,
  pick a listing time under **Filter > Auction deposit in profit**. Hovering over a recipe always shows all three deposits.
- Deposits are 5%, 20% and 60% of the vendor price for 2, 8 and 24 hours. If the game charges you something else for an item,
  the addon remembers that instead. Neutral auction houses charge more and take a bigger cut; profit assumes your faction's.
- Vendor material prices start from built-in defaults and are replaced when you open a merchant who sells the item.
- Enchants cast straight onto gear are left out because there is no item to sell.
- Your own sale results are shared by all characters on the account.

## Crafting Queue
The queue is shared by all your characters. One that does not know a recipe shows who can craft it, and can still buy the materials.
**Cost** and **Profit** are for all crafts of an item together.
What any of your characters has counts, so nothing is bought twice; an asterisk marks what is not in your bags. Log in once with
each crafter for the others to know its recipes.

1. Select a recipe, set the number of crafts and click **Add to Queue** (or right-click a row to add one).
2. On the **Crafting Queue** tab, **Search Materials** looks up everything the whole queue still needs in one go.
3. Click **Craft Next** until the queue is empty. Materials you craft yourself come first, each in one batch big enough for the
   whole queue, followed by the final items. It
   becomes an **Open ...** button when the next craft belongs to another profession.

To craft something out of turn, click its row in the queue. It makes as many of that item as your bags allow, or, when none can
be made yet, crafts the materials it needs first. Hover over the row to see what a click will do.

Click the small plus in front of an item to see the components it needs, or tick **Show components under each item** to open all of
them. You can click a component to make just that one. Drag items up or down to change their order, or right-click for the same.
**Craft Next** still makes all components first, then the final items in your order.

Use the plus and minus buttons to change a count (hold Shift for 5). Right-click a row to craft it first or remove it.
Items you craft yourself in the Professions window are taken off the queue too.

## Vendor marks
**Mark Vendors** on the queue tab marks the nearest known vendors for everything the queue still needs from merchants. They
show on the world map, and the game's own waypoint leads to the closest one, moving on as you buy things. To mark a vendor for
one material, click its row in any materials list.

Vendor locations are built in, so no other addon is needed. Merchants you open yourself are remembered too, and replace the
built-in entry for that vendor.
Distances are straight lines, so mountains and water are not taken into account.

## At a merchant
Items your crafting queue still needs are highlighted in the merchant window with the number to buy. A page arrow lights up when
there is more on another page. **Buy Needed** buys all of them, after showing the list and the total. Items that are cheaper on the auction house, or that you already have enough of, are left alone.

## Hiding items
Right-click a row and choose **Hide from list**. To bring items back, open **Filter > Hidden items** and turn on
**Show hidden items**, then right-click a faded row and choose **Stop hiding**. Hidden items are shared by all characters.

## Resizing
Drag the grip in the bottom right corner. The size is remembered. When the window gets too narrow for every column, the Crafts
list hides Sold, Can Make, Make, On Hand, Profit %, Sells For and Crafter in that order; Materials, Profit and Sell Speed always stay.
Hovering over a row still shows the hidden details.

## Goblin voice lines
A goblin greets you when you open the window, says goodbye when you close it and speaks up when the crafting queue is finished.
Turn him off with **Filter > Goblin voice lines** or by right-clicking the minimap button. He follows the game's dialog volume.

## Commands
- `/grub` opens or closes the window.
- `/grub guide` shows the getting started guide again.
- `/grub reset` puts the window and the Grubworks tabs back to their default places.
- `/grub forget Name` stops counting items held by a deleted or renamed character.
- `/grub mini` opens or closes the shopping list window.
- `/grub minimap` shows or hides the minimap button.

## Credits and licence
`VendorData.lua`, `RecipeData.lua` and `SourceData.lua` are extracts of [ForeverDB](https://github.com/foreverfraddons/forever-db), used under the GNU GPL v3.0. Its
sources and their licences are listed in the `Licenses` folder. Keep that folder with the addon if you share it. The three files hold
plain text packed with Deflate and Base64; each says at the top what the text looks like.

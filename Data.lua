local _, ns = ...

-- Fallback vendor prices (copper each) for common profession reagents, used
-- only until you have opened a merchant who sells the item. These are the
-- original 1.12 prices; anything you see at a real vendor replaces them.
ns.DEFAULT_VENDOR_PRICES = {
	[159] = 5,       -- Refreshing Spring Water
	[2320] = 10,     -- Coarse Thread
	[2321] = 100,    -- Fine Thread
	[2324] = 25,     -- Bleach
	[2325] = 1000,   -- Black Dye
	[2604] = 50,     -- Red Dye
	[2605] = 100,    -- Green Dye
	[2678] = 2,      -- Mild Spices
	[2692] = 8,      -- Hot Spices
	[2880] = 100,    -- Weak Flux
	[3371] = 4,      -- Empty Vial
	[3372] = 40,     -- Leaded Vial
	[3466] = 2000,   -- Strong Flux
	[3713] = 32,     -- Soothing Spices
	[3857] = 500,    -- Coal
	[4289] = 50,     -- Salt
	[4291] = 500,    -- Silken Thread
	[4340] = 350,    -- Gray Dye
	[4341] = 500,    -- Yellow Dye
	[4342] = 2500,   -- Purple Dye
	[4470] = 38,     -- Simple Wood
	[6217] = 124,    -- Copper Rod
	[4399] = 200,    -- Wooden Stock
	[4400] = 2000,   -- Heavy Stock
	[6260] = 50,     -- Blue Dye
	[6261] = 1000,   -- Orange Dye
	[8343] = 2000,   -- Heavy Silken Thread
	[8925] = 500,    -- Crystal Vial
	[10290] = 2500,  -- Pink Dye
	[11291] = 4500,  -- Star Wood
	[14341] = 5000,  -- Rune Thread
}

-- Recipes gated by a long cooldown. They are never used as a cheap way to make
-- an intermediate material, because you could not repeat them for a batch.
-- The ones marked "transmute" share one cooldown.
ns.COOLDOWN_RECIPES = {
	[11479] = "transmute",  -- Transmute: Iron to Gold
	[11480] = "transmute",  -- Transmute: Mithril to Truesilver
	[17187] = "transmute",  -- Transmute: Arcanite
	[17559] = "transmute",  -- Transmute: Air to Fire
	[17560] = "transmute",  -- Transmute: Fire to Earth
	[17561] = "transmute",  -- Transmute: Earth to Water
	[17562] = "transmute",  -- Transmute: Water to Air
	[17563] = "transmute",  -- Transmute: Undeath to Water
	[17564] = "transmute",  -- Transmute: Water to Undeath
	[17565] = "transmute",  -- Transmute: Life to Earth
	[17566] = "transmute",  -- Transmute: Earth to Life
	[18560] = true,  -- Mooncloth
	[19566] = true,  -- Salt Shaker
	[25146] = true,  -- Transmute: Elemental Fire
}

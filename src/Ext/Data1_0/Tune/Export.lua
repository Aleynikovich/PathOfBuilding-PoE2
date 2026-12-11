-- Path of Slop #58: what the 1.0 export needs so that every gem calculates without an error. Only that: numbers and
-- mechanics belong to the per-weapon files after this one.
return {
	skills = function(skills, mod, flag, skill)
		-- Frozen Spite's Ice Fragments: 1.0 renamed the stat that sets the damage (10% of the enemy's maximum life, in
		-- the export). PoB's stat map knows the 0.x name only, so the explosion had no damage multiplier and the
		-- calculation failed.
		local iceFragments = skills["TriggeredSupportFrozenSpiteIceFragmentPlayer"]
		iceFragments.statSets[1].statMap["ice_fragments_%_enemy_maximum_life_dealt_as_secondary_cold_damage"] = {
			skill("corpseExplosionLifeMultiplier", nil),
			div = 100,
		}

		-- Bone Shrapnel Explosion: 1.0's data has no stat for the share of the target's life it deals, so the
		-- calculation failed. 1.0.0's patch notes change only its description ("not a functional change"), so it keeps
		-- the 25% PoB's 0.x data has, until #65 finds 1.0's number.
		table.insert(skills["TriggeredBoneShrapnelPlayer"].statSets[1].constantStats, { "support_bone_shrapnel_physical_damage_equal_to_%_monster_life", 25 })
	end,
}

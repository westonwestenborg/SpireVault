/// Decision cues for one active character. Mechanics were checked against the
/// v0.114.0 Spire Codex snapshot pinned by the catalog importer. See
/// docs/coach-character-guidance.md for the evidence and release checks.
public enum CoachCharacterGuidance {
    /// The character is the normalized ID from the live save. A nil result
    /// leaves the shared decision rubric in place.
    public static func promptBlock(release: CoachGameCatalog.GameRelease?, character: String?) -> String? {
        guard let release, release.version == "v0.114.0", release.commit == "a7b9a9c0" else { return nil }

        let notes: String
        switch character {
        case "ironclad":
            notes = """
            Character coaching notes for The Ironclad
            - Strength raises attack damage. Vulnerable raises attack damage taken. Compare setup energy with the attacks you can still play and the damage you can prevent now.
            - Exhaust removes a card for this fight. Which cards can you spare, and does the deck already turn Exhaust into draw, Block, or damage?
            - If Burning Blood is still equipped, include its end-of-fight healing when comparing lines. Check whether you can survive the incoming attack first.
            """
        case "silent":
            notes = """
            Character coaching notes for The Silent
            - Sly plays a card for free when you discard it from hand before the end of your turn. Can your draw and discard effects line up without losing the Block you need?
            - Poison makes the target lose HP at the start of its turn. Will it finish the threat in time, or does the deck need immediate damage?
            - Shivs are zero-energy attacks that Exhaust. Count what their damage does this turn, then value Shiv payoffs only as far as your current deck can supply them.
            """
        case "regent":
            notes = """
            Character coaching notes for The Regent
            - Count Stars and energy separately. Which Star costs can the deck reliably pay, and do you need to save Stars for another payoff?
            - The first Forge each fight adds Sovereign Blade to your hand. Forge raises the Blade's damage, and Retain keeps it in hand at turn end. Can you afford its energy now, or is it worth waiting?
            - When offered more setup, ask whether it fills the deck's next need. Compare it with immediate Block, damage to multiple enemies, or draw to reach a payoff.
            """
        case "necrobinder":
            notes = """
            Character coaching notes for The Necrobinder
            - Summon brings in Osty or raises his maximum HP for this fight if he is already summoned. Check his current HP and the exact text of attacks that depend on him before sequencing.
            - Doom kills at the end of the enemy's turn when Doom is at least the enemy's remaining HP. Count direct damage toward that threshold and plan for the attack that can happen first.
            - Souls draw cards. When valuing more draw, check what the deck can reach and whether it has the energy to play those cards in time.
            """
        case "defect":
            notes = """
            Character coaching notes for The Defect
            - Channel puts an Orb into a slot. If the slots are full, it Evokes an Orb, consuming it for its Evoke effect. Use the visible order and compare the immediate effect with keeping the Orb for its passive effect.
            - Focus improves Orb effects. Check the deck's Orb supply and how soon Focus can help before spending energy on setup.
            - Compare draw and Orb setup with Block and damage available this turn. Can the deck handle the next threat before its Orb effects build up?
            """
        case "fool":
            notes = """
            Character coaching notes for The Fool
            - Cho, Ki, and Wah Melodies activate when you play the matching card that turn. Check which matching cards actually share a hand and whether playing a Melody setup card first improves this turn's payoff.
            - Shooting an Arrow Impales a target. Check available Arrows and the hits still needed to Dislodge one before relying on another shot.
            - Sadness is unplayable and Retained. When gaining Sadness, weigh the immediate effect against how consistently the deck can Exhaust it or turn it into Joy, which gives energy and draw.
            """
        default:
            return nil
        }

        return notes + """

        Use the cues relevant to this choice. Explain keywords when they matter, and cite specific cards only if verified in the current deck or options.
        """
    }
}

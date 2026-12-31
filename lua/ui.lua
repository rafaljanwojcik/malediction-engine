-- UI_Engine: screen-space HUD for the Malediction rules engine.
--
-- Provides: phase indicator, round counter, echo/mastery per player,
-- advance-phase button, pass-to-player button.
--
-- Strategy: append engine panel XML to existing UI on load, then
-- update values via UI.setAttribute / UI.setValue.

UI_Engine = {}

-- ============================================================
-- XML template for engine HUD panels
-- ============================================================

local ENGINE_XML = [[
<Panel id="engineHud"
    height="222"
    width="520"
    rectAlignment="UpperRight"
    offsetXY="-10 -80"
    color="rgba(0,0,0,0)"
    allowDragging="true"
    returnToOriginalPositionWhenReleased="false"
    active="false">

    <!-- Top bar: round, phase, active player -->
    <Panel id="engineTopBar"
        height="36"
        width="520"
        rectAlignment="UpperCenter"
        color="#1a1a2eEE"
        outline="#4a4a6a"
        padding="6">
        <HorizontalLayout spacing="10">
            <Text id="engineRound"
                text="Round: 1"
                color="#FFFFFF"
                fontSize="16"
                fontStyle="Bold"
                alignment="MiddleLeft"
                preferredWidth="120" />
            <Text id="enginePhase"
                text="Phase: SETUP"
                color="#FFD700"
                fontSize="16"
                fontStyle="Bold"
                alignment="MiddleCenter"
                flexibleWidth="1" />
            <Text id="engineActivePlayer"
                text="P1 Turn"
                color="#FF6B6B"
                fontSize="16"
                fontStyle="Bold"
                alignment="MiddleRight"
                preferredWidth="120" />
        </HorizontalLayout>
    </Panel>

    <!-- S32: the per-seat reaction-prompt switch. A reactive swift interrupts
         the OTHER player's action, so a seat holding several of them is asked
         repeatedly at moments it did not choose; this is the opt out, and it
         shows BOTH seats' setting so a player can see at a glance why their
         opponent is never being asked.
         Anchored UpperLeft with a negative X so it sits immediately left of
         engineTopBar rather than inside it: that row is a three-cell
         HorizontalLayout whose Phase cell is already down to 248px, and a
         fourth cell would clip "Phase: ACTION" at fontSize 16 Bold.
         Children are not clipped to the parent here (engineKnockback already
         hangs 600px below a 222px panel), so overflowing left is legal.
         NO DOUBLE HYPHEN anywhere in this comment: it is illegal XML, and TTS
         answers by discarding the WHOLE setXml document in silence, which
         uninstalls the entire engine UI. validate_xml_fragments in
         scripts/build_lua.py checks for it. -->
    <Panel id="engineReactionToggle"
        height="36"
        width="190"
        rectAlignment="UpperLeft"
        offsetXY="-198 0"
        color="#1a1a2eEE"
        outline="#cc6a4a"
        padding="4">
        <Button id="engineReactionToggleBtn"
            text="Reactions  P1:ON  P2:ON"
            onClick="onSwiftPromptsToggle"
            textColor="#FFB060"
            colors="#2a1a1a|#4a2a2a|#1a0a0a|#2a1a1a88"
            fontStyle="Bold"
            fontSize="13" />
    </Panel>

    <!-- S81 (BOT-f): who drives the Blue seat, Human or Bot. The bot roster
         is a session property and is not saved, so after a reload the seat
         reads Human and this button re-arms the bot. Directly under the
         reaction switch, same width and the same overflow-left placement.
         ASCII only, and no double hyphen in this comment (see above). -->
    <Panel id="engineBotToggle"
        height="36"
        width="190"
        rectAlignment="UpperLeft"
        offsetXY="-198 -40"
        color="#1a1a2eEE"
        outline="#4a8acc"
        padding="4">
        <Button id="engineBotToggleBtn"
            text="Blue: Human"
            onClick="onBotSeatToggle"
            textColor="#80B0FF"
            colors="#1a1a2a|#2a2a4a|#0a0a1a|#1a1a2a88"
            fontStyle="Bold"
            fontSize="13" />
    </Panel>

    <!-- S262: the table cues switch (glows, rising numbers, the HUD count;
         lua/cues.lua). One setting for the whole table, saved with the game.
         The third row of the left column, a full size row under the bot
         toggle, same width and the same overflow-left placement.
         The column (Reactions, Bot, Cues, Manual) is laid out from the rows
         it shows by UI_Engine.paint_side_column (UI_Engine.SIDE_ROW_LAYOUT):
         the shown rows stack from y 0 with no empty slot, 36 high, padding 4,
         fontSize 13, 40 apart while one to three show; 27 high, padding 3,
         fontSize 12, 30 apart when all four show, the last ending at y -117.
         Declared here is the usual set, Bot shown and Manual hidden: three
         rows at y 0, -40 and -80. The prompt and waiting bars (680 wide from
         the HUD's right edge) start at y -146 and reach 160 px past the HUD's
         left edge, under this column, so every layout stays clear of them
         (spec/s262_cues_spec.lua checks every panel in every layout).
         ASCII only, and no double hyphen in this comment (see above). -->
    <Panel id="engineCuesToggle"
        height="36"
        width="190"
        rectAlignment="UpperLeft"
        offsetXY="-198 -80"
        color="#1a1a2eEE"
        outline="#6a6a8a"
        padding="4">
        <Button id="engineCuesToggleBtn"
            text="Cues: ON"
            tooltip="Glows and rising numbers on the table when something happens"
            onClick="onCuesToggle"
            textColor="#C8C8E0"
            colors="#1a1a2a|#2a2a4a|#0a0a1a|#1a1a2a88"
            fontStyle="Bold"
            fontSize="13" />
    </Panel>

    <!-- S95 B2 (ruling R-9): hand this game over to manual play. The fourth
         and last row of the left column, under the cues switch, same width
         and the same overflow-left placement. Shown only while an engine game
         is in progress and no seat is a bot (UI_Engine.manual_play_available,
         painted by UI_Engine.update). Declared hidden, in its place in the
         four row layout (y -90, 27 high, padding 3, fontSize 12); the paint
         that shows it lays the whole column out again (see the cues switch
         comment above). The click opens engineManualConfirm;
         nothing changes until that confirm.
         ASCII only, and no double hyphen in this comment (see above). -->
    <Panel id="engineManualToggle"
        height="27"
        width="190"
        rectAlignment="UpperLeft"
        offsetXY="-198 -90"
        color="#1a1a2eEE"
        outline="#a08a4a"
        padding="3"
        active="false">
        <Button id="engineManualToggleBtn"
            text="Switch to manual play"
            tooltip="Turn the rules engine off and finish this game yourselves"
            onClick="onManualPlayClick"
            textColor="#E0C080"
            colors="#2a2a1a|#4a4a2a|#1a1a0a|#2a2a1a88"
            fontStyle="Bold"
            fontSize="12" />
    </Panel>

    <!-- Hint: next-step guidance below the phase tracker.
         The `text` below is the PLACEHOLDER, shown between UI.setXml and the
         first UI_Engine.update(). It advertised "press Advance Phase" until
         C#8: a button the 2H-22 HUD slim-down deleted, so the very first
         thing a fresh table said was to press something that is not there.
         Content box is 520 - 12 = 508px wide and 38 - 12 = 26px tall, and at
         fontSize 13 (~15.8px lines) that is ONE line. Line two clips.
         NO DOUBLE HYPHEN anywhere in this comment: XML forbids it inside
         a comment, and TTS drops the ENTIRE setXml document without
         reporting a thing when it appears. build_lua.py checks for it. -->
    <Panel id="engineHint"
        height="38"
        width="520"
        rectAlignment="UpperCenter"
        offsetXY="0 -38"
        color="#1a1a2eCC"
        outline="#FFD700"
        padding="6">
        <Text id="engineHintText"
            text="Load decks and select seekers to begin"
            color="#FFD700"
            fontSize="13"
            fontStyle="Italic"
            alignment="MiddleCenter"
            flexibleWidth="1" />
    </Panel>

    <!-- Player info row -->
    <Panel id="enginePlayerInfo"
        height="30"
        width="520"
        rectAlignment="UpperCenter"
        offsetXY="0 -78"
        color="#1a1a2eCC"
        outline="#4a4a6a"
        padding="4">
        <!-- S262: each seat's line sits in its own cell with one overlay
             over it (declared after it, so drawn on top). The overlay carries
             the same line with everything transparent except the counting
             figure, drawn opaque and larger by a size tag, while the base line
             hides that figure, so the figure seems to grow and snap back
             (lua/cues.lua, the HUD pulse). Overflow on both axes, or the grown
             glyph is clipped by the cell. Empty text when no pulse runs, so
             the cell shows exactly the base line. No double hyphen here. -->
        <HorizontalLayout spacing="8">
            <Panel flexibleWidth="1">
                <Text id="engineP1Info"
                    text="P1  Echo: 0  Mastery: 0"
                    color="#FF6B6B"
                    fontSize="14"
                    alignment="MiddleLeft" />
                <Text id="engineP1InfoGlow1"
                    text=""
                    color="#FFFFFF"
                    fontSize="14"
                    alignment="MiddleLeft"
                    offsetXY="0 0"
                    verticalOverflow="Overflow"
                    horizontalOverflow="Overflow"
                    raycastTarget="false" />
            </Panel>
            <Panel flexibleWidth="1">
                <Text id="engineP2Info"
                    text="P2  Echo: 0  Mastery: 0"
                    color="#6BA3FF"
                    fontSize="14"
                    alignment="MiddleRight" />
                <Text id="engineP2InfoGlow1"
                    text=""
                    color="#FFFFFF"
                    fontSize="14"
                    alignment="MiddleRight"
                    offsetXY="0 0"
                    verticalOverflow="Overflow"
                    horizontalOverflow="Overflow"
                    raycastTarget="false" />
            </Panel>
        </HorizontalLayout>
    </Panel>

    <!-- Activation info bar (AP display, hidden when no activation) -->
    <Panel id="engineActivation"
        height="30"
        width="520"
        rectAlignment="UpperCenter"
        offsetXY="0 -112"
        color="#2a1a2eDD"
        outline="#6a4a7a"
        padding="4"
        active="false">
        <HorizontalLayout spacing="8">
            <Text id="engineActivationInfo"
                text=""
                color="#FFD700"
                fontSize="15"
                fontStyle="Bold"
                alignment="MiddleCenter"
                flexibleWidth="1" />
        </HorizontalLayout>
    </Panel>

    <!-- Inline prompt area for decisions. Anchored UpperRight rather than
         UpperCenter because this panel is wider than engineHud (680 vs 520):
         centering would overflow ~80 px past the right screen edge. -->
    <Panel id="enginePrompt"
        height="50"
        width="680"
        rectAlignment="UpperRight"
        offsetXY="0 -146"
        color="#1a1a2eEE"
        outline="#FFD700"
        padding="6"
        active="false">
        <HorizontalLayout spacing="8">
            <!-- Seat-identity badge (S25 Stage C). A SEPARATE element rather
                 than a prefix on enginePromptText: eleven prompt builders
                 below already bake a player number into their own text, and
                 the placement banner writes "Player 1 (Red)" in full, so a
                 prefix would have to text-sniff to avoid double-naming them.
                 A distinct element cannot double-name by construction, and
                 costs those builders no churn. Painted (and cleared,
                 unconditionally) by _show_hud_prompt, the single chokepoint
                 all ~100 prompt sites reach, including the seven that bypass
                 UI_Decision.show.
                 NB: no double hyphen anywhere in this comment. It is illegal
                 XML, and TTS answers by discarding the WHOLE setXml document
                 in silence, which uninstalls the entire engine UI. See
                 validate_xml_fragments in scripts/build_lua.py. -->
            <Text id="enginePromptOwner"
                text=""
                color="#FFD700"
                fontSize="15"
                fontStyle="Bold"
                alignment="MiddleCenter"
                preferredWidth="86"
                active="false" />
            <Text id="enginePromptText"
                text=""
                color="#DDDDDD"
                fontSize="14"
                alignment="MiddleCenter"
                flexibleWidth="1" />
            <Panel id="enginePromptModeChargeArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="enginePromptModeChargeArrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="enginePromptModeCharge"
                text="Charge"
                onClick="onToggleChargeMode"
                textColor="#FFFFFF"
                colors="#4a3515|#6a5525|#3a2510|#4a351588"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="80"
                preferredHeight="32"
                active="false" />
            <Panel id="enginePromptModeShiftArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="enginePromptModeShiftArrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="enginePromptModeShift"
                text="Shift"
                onClick="onToggleShiftMode"
                textColor="#FFFFFF"
                colors="#15354a|#25556a|#10253a|#15354a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="80"
                preferredHeight="32"
                active="false" />
            <Panel id="enginePromptBtn1ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="enginePromptBtn1Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="enginePromptBtn1"
                text=""
                onClick="onDecisionBtn1"
                textColor="#FFFFFF"
                colors="#2d5a27|#3d7a37|#1d4a17|#2d5a2788"
                fontStyle="Bold"
                fontSize="14"
                preferredWidth="140"
                preferredHeight="32"
                active="false" />
            <Panel id="enginePromptBtn2ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="enginePromptBtn2Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="enginePromptBtn2"
                text=""
                onClick="onDecisionBtn2"
                textColor="#FFFFFF"
                colors="#5a2727|#7a3737|#4a1717|#5a272788"
                fontStyle="Bold"
                fontSize="14"
                preferredWidth="140"
                preferredHeight="32"
                active="false" />
        </HorizontalLayout>
    </Panel>

    <!-- S193 (2.2 / 6.12): the waiting line. Online only, painted for the
         seat that does NOT own the prompt on screen (its visibility names that
         seat), saying what the owner is doing: Blue is bidding, Blue is
         deploying, Blue is activating Tarok Beast. Same place and size as
         enginePrompt, which that seat cannot see while the prompt is owned.
         A reaction window reads only Waiting for the other player. UI_Decision._paint_waiting.
         ASCII only, and no double hyphen in this comment. -->
    <Panel id="engineWaiting"
        height="50"
        width="680"
        rectAlignment="UpperRight"
        offsetXY="0 -146"
        color="#1a1a2eEE"
        outline="#6a6a8a"
        padding="6"
        active="false">
        <Text id="engineWaitingText"
            text=""
            color="#C8C8DD"
            fontSize="15"
            fontStyle="Italic"
            alignment="MiddleCenter" />
    </Panel>

    <!-- S413 (owner, 2026-12-30): the agent's planning step, past the 90 s
         a stalled decision waits for its popup. The planning step has no
         popup: this strip under the prompt bar says why the wait is long,
         and holds a small grey Switch to Normal at its bottom right, the
         popup's own handler. Shown and hidden by agent_link.lua
         AL._paint_plan_wait. Same slot as engineSkills, which only the
         action menu shows. ASCII only, and no double hyphen here. -->
    <Panel id="engineAgentPlanWait"
        height="44"
        width="680"
        rectAlignment="UpperRight"
        offsetXY="0 -202"
        color="#1a1a2eEE"
        outline="#6a6a8a"
        padding="6"
        active="false">
        <HorizontalLayout spacing="8" childAlignment="LowerRight" childForceExpandWidth="false"
            childForceExpandHeight="false">
            <Text id="engineAgentPlanWaitText"
                text=""
                color="#C8C8DD"
                fontSize="13"
                fontStyle="Italic"
                alignment="MiddleLeft"
                horizontalOverflow="Wrap"
                flexibleWidth="1"
                preferredHeight="32" />
            <Button id="engineAgentPlanSwitchBtn"
                text="Switch to Normal"
                onClick="onAgentStuckSwitch"
                tooltip="The bot (Normal) plays Blue for the rest of the game"
                tooltipPosition="Below"
                textColor="#A8A8B0"
                colors="#3A3A42|#4A4A54|#2E2E34|#3A3A4288"
                fontSize="12"
                preferredWidth="118"
                preferredHeight="24" />
        </HorizontalLayout>
    </Panel>

    <!-- Unit-specific AP-skill panel: surfaces below the prompt during
         action_choose_action when the activated unit has at least one
         currently-usable AP-skill. Collapsed by default — only the
         toggle button shows; clicking it reveals the per-skill buttons
         to keep the action HUD compact during planning. -->
    <Panel id="engineSkills"
        height="44"
        width="680"
        rectAlignment="UpperRight"
        offsetXY="0 -202"
        color="#1a2a2eEE"
        outline="#9a6acc"
        padding="6"
        active="false">
        <HorizontalLayout spacing="8">
            <Panel id="engineSkillsToggleArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="engineSkillsToggleArrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSkillsToggle"
                text="Skills"
                onClick="onSkillsToggle"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30" />
            <Panel id="engineSkillBtn1ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="engineSkillBtn1Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSkillBtn1"
                text=""
                onClick="onSkillBtn1Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSkillBtn2ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="engineSkillBtn2Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSkillBtn2"
                text=""
                onClick="onSkillBtn2Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSkillBtn3ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="engineSkillBtn3Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSkillBtn3"
                text=""
                onClick="onSkillBtn3Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSkillBtn4ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="engineSkillBtn4Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSkillBtn4"
                text=""
                onClick="onSkillBtn4Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSkillBtn5ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="engineSkillBtn5Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSkillBtn5"
                text=""
                onClick="onSkillBtn5Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSkillBtn6ArrowHost" preferredWidth="0" flexibleWidth="0" active="false">
                <Text id="engineSkillBtn6Arrow" rectAlignment="MiddleCenter" offsetXY="38 30"
                    text="&#9660;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSkillBtn6"
                text=""
                onClick="onSkillBtn6Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
        </HorizontalLayout>
    </Panel>

    <!-- Active-relic panel (Phase 2H-36): mirrors engineSkills but surfaces
         0-AP per-activation relic abilities (Fang of the Damned, Spelleater
         Mask). Distinct from engineSkills so the player can't confuse a 2-AP
         skill with a free relic activation. Offset further down because
         engineSkills sits at -202. -->
    <Panel id="engineActiveRelics"
        height="44"
        width="680"
        rectAlignment="UpperRight"
        offsetXY="0 -252"
        color="#2a1a2eEE"
        outline="#cca06a"
        padding="6"
        active="false">
        <HorizontalLayout spacing="8">
            <Button id="engineRelicsToggle"
                text="Relics"
                onClick="onRelicsToggle"
                textColor="#FFFFFF"
                colors="#6a4a2a|#8a6a3a|#5a3a1a|#6a4a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30" />
            <Button id="engineRelicBtn1"
                text=""
                onClick="onRelicBtn1Click"
                textColor="#FFFFFF"
                colors="#6a4a2a|#8a6a3a|#5a3a1a|#6a4a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Button id="engineRelicBtn2"
                text=""
                onClick="onRelicBtn2Click"
                textColor="#FFFFFF"
                colors="#6a4a2a|#8a6a3a|#5a3a1a|#6a4a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Button id="engineRelicBtn3"
                text=""
                onClick="onRelicBtn3Click"
                textColor="#FFFFFF"
                colors="#6a4a2a|#8a6a3a|#5a3a1a|#6a4a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Button id="engineRelicBtn4"
                text=""
                onClick="onRelicBtn4Click"
                textColor="#FFFFFF"
                colors="#6a4a2a|#8a6a3a|#5a3a1a|#6a4a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
        </HorizontalLayout>
    </Panel>

    <!-- Legacy-ability panel (S28 Stage E): mirrors engineActiveRelics but
         surfaces abilities granted by a SEEKER LEGACY rather than by a relic
         or a unit skill. Today the only member is Runefold Acquisition
         (play a basic/elite spell from your own discard for +1 echo). Distinct
         panel rather than an overload of engineActiveRelics so a legacy
         ability is never mistaken for a relic activation, and so future
         legacy-granted abilities have a home. Offset further down again
         because engineActiveRelics sits at -252. -->
    <Panel id="engineLegacies"
        height="44"
        width="680"
        rectAlignment="UpperRight"
        offsetXY="0 -302"
        color="#1a2e26EE"
        outline="#6acc9a"
        padding="6"
        active="false">
        <HorizontalLayout spacing="8">
            <Button id="engineLegaciesToggle"
                text="Legacy"
                onClick="onLegaciesToggle"
                textColor="#FFFFFF"
                colors="#2a6a4a|#3a8a6a|#1a5a3a|#2a6a4a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30" />
            <Button id="engineLegacyBtn1"
                text=""
                onClick="onLegacyBtn1Click"
                textColor="#FFFFFF"
                colors="#2a6a4a|#3a8a6a|#1a5a3a|#2a6a4a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Button id="engineLegacyBtn2"
                text=""
                onClick="onLegacyBtn2Click"
                textColor="#FFFFFF"
                colors="#2a6a4a|#3a8a6a|#1a5a3a|#2a6a4a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Button id="engineLegacyBtn3"
                text=""
                onClick="onLegacyBtn3Click"
                textColor="#FFFFFF"
                colors="#2a6a4a|#3a8a6a|#1a5a3a|#2a6a4a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
            <Button id="engineLegacyBtn4"
                text=""
                onClick="onLegacyBtn4Click"
                textColor="#FFFFFF"
                colors="#2a6a4a|#3a8a6a|#1a5a3a|#2a6a4a88"
                fontStyle="Bold"
                fontSize="13"
                preferredWidth="140"
                preferredHeight="30"
                active="false" />
        </HorizontalLayout>
    </Panel>

    <!-- Spelleater spell-pick popup (Phase 2H-36): vertical list of spells
         in the activated unit's owner's hand. Surfaced when the player clicks
         the Spelleater button. Sized for up to 6 spells (realistic max hand
         size). Wider rectAlignment matches enginePrompt to avoid clipping. -->
    <Panel id="engineSpellPick"
        height="260"
        width="320"
        rectAlignment="UpperRight"
        offsetXY="-10 -302"
        color="#1a1a2eEE"
        outline="#cca06a"
        padding="8"
        active="false">
        <VerticalLayout spacing="6">
            <Text id="engineSpellPickTitle"
                text="Pick a spell"
                color="#FFD700"
                fontSize="14"
                fontStyle="Bold"
                alignment="MiddleCenter"
                preferredHeight="22" />
            <Button id="engineSpellPickBtn1"
                text=""
                onClick="onSpellPickBtn1Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineSpellPickBtn2"
                text=""
                onClick="onSpellPickBtn2Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineSpellPickBtn3"
                text=""
                onClick="onSpellPickBtn3Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineSpellPickBtn4"
                text=""
                onClick="onSpellPickBtn4Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineSpellPickBtn5"
                text=""
                onClick="onSpellPickBtn5Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineSpellPickBtn6"
                text=""
                onClick="onSpellPickBtn6Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
        </VerticalLayout>
    </Panel>

    <!-- Phase 2H-42: discard-spell picker — used by Spell Recall (Ring of
         Time). Mirrors engineSpellPick: 6 slot buttons, surfaced when the
         player clicks a discard_spell-filter skill. Slots for spells that
         still need a target (v1 limitation) are rendered with interactable
         disabled and a "(needs target)" suffix. -->
    <Panel id="engineDiscardPick"
        height="260"
        width="320"
        rectAlignment="UpperRight"
        offsetXY="-10 -302"
        color="#1a1a2eEE"
        outline="#cca06a"
        padding="8"
        active="false">
        <VerticalLayout spacing="6">
            <Text id="engineDiscardPickTitle"
                text="DISCARD RECALL"
                color="#FFD700"
                fontSize="14"
                fontStyle="Bold"
                alignment="MiddleCenter"
                preferredHeight="22" />
            <Button id="engineDiscardPickBtn1"
                text=""
                onClick="onDiscardPickBtn1Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineDiscardPickBtn2"
                text=""
                onClick="onDiscardPickBtn2Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineDiscardPickBtn3"
                text=""
                onClick="onDiscardPickBtn3Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineDiscardPickBtn4"
                text=""
                onClick="onDiscardPickBtn4Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineDiscardPickBtn5"
                text=""
                onClick="onDiscardPickBtn5Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineDiscardPickBtn6"
                text=""
                onClick="onDiscardPickBtn6Click"
                textColor="#FFFFFF"
                colors="#4a2a6a|#6a3a8a|#3a1a5a|#4a2a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
        </VerticalLayout>
    </Panel>

    <!-- Phase 2H-49: swift-reaction picker. Surfaced when the engine
         raises a swift_reaction pending_decision (one of the four CPS
         callsites converted in 2H-48 fires). 6 slot buttons for the
         responder's available swifts; Pass routes through enginePrompt
         btn2 (handled specially in onDecisionBtn2). Reddish-orange
         accent (vs engineSpellPick's purple) signals "react now". -->
    <Panel id="engineSwiftReaction"
        height="260"
        width="320"
        rectAlignment="UpperRight"
        offsetXY="-10 -302"
        color="#2a1a1aEE"
        outline="#cc6a4a"
        padding="8"
        active="false">
        <VerticalLayout spacing="6">
            <Text id="engineSwiftReactionTitle"
                text="SWIFT REACTION"
                color="#FFB060"
                fontSize="14"
                fontStyle="Bold"
                alignment="MiddleCenter"
                preferredHeight="22" />
            <Panel id="engineSwiftReactionBtn1ArrowHost" preferredHeight="0" flexibleHeight="0" active="false">
                <Text id="engineSwiftReactionBtn1Arrow" rectAlignment="MiddleLeft" offsetXY="-34 -21"
                    text="&#9654;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSwiftReactionBtn1"
                text=""
                onClick="onSwiftReactionBtn1Click"
                textColor="#FFFFFF"
                colors="#6a3a2a|#8a5a3a|#5a2a1a|#6a3a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSwiftReactionBtn2ArrowHost" preferredHeight="0" flexibleHeight="0" active="false">
                <Text id="engineSwiftReactionBtn2Arrow" rectAlignment="MiddleLeft" offsetXY="-34 -21"
                    text="&#9654;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSwiftReactionBtn2"
                text=""
                onClick="onSwiftReactionBtn2Click"
                textColor="#FFFFFF"
                colors="#6a3a2a|#8a5a3a|#5a2a1a|#6a3a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSwiftReactionBtn3ArrowHost" preferredHeight="0" flexibleHeight="0" active="false">
                <Text id="engineSwiftReactionBtn3Arrow" rectAlignment="MiddleLeft" offsetXY="-34 -21"
                    text="&#9654;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSwiftReactionBtn3"
                text=""
                onClick="onSwiftReactionBtn3Click"
                textColor="#FFFFFF"
                colors="#6a3a2a|#8a5a3a|#5a2a1a|#6a3a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSwiftReactionBtn4ArrowHost" preferredHeight="0" flexibleHeight="0" active="false">
                <Text id="engineSwiftReactionBtn4Arrow" rectAlignment="MiddleLeft" offsetXY="-34 -21"
                    text="&#9654;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSwiftReactionBtn4"
                text=""
                onClick="onSwiftReactionBtn4Click"
                textColor="#FFFFFF"
                colors="#6a3a2a|#8a5a3a|#5a2a1a|#6a3a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSwiftReactionBtn5ArrowHost" preferredHeight="0" flexibleHeight="0" active="false">
                <Text id="engineSwiftReactionBtn5Arrow" rectAlignment="MiddleLeft" offsetXY="-34 -21"
                    text="&#9654;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSwiftReactionBtn5"
                text=""
                onClick="onSwiftReactionBtn5Click"
                textColor="#FFFFFF"
                colors="#6a3a2a|#8a5a3a|#5a2a1a|#6a3a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Panel id="engineSwiftReactionBtn6ArrowHost" preferredHeight="0" flexibleHeight="0" active="false">
                <Text id="engineSwiftReactionBtn6Arrow" rectAlignment="MiddleLeft" offsetXY="-34 -21"
                    text="&#9654;" color="#FFD21A"
                    fontSize="24" fontStyle="Bold" outline="#141012" outlineSize="2 2"
                    width="34" height="30" alignment="MiddleCenter" raycastTarget="false" />
            </Panel>
            <Button id="engineSwiftReactionBtn6"
                text=""
                onClick="onSwiftReactionBtn6Click"
                textColor="#FFFFFF"
                colors="#6a3a2a|#8a5a3a|#5a2a1a|#6a3a2a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
        </VerticalLayout>
    </Panel>

    <!-- Phase 2H-50 §60: Knockback picker. Decline + 1..5" buttons; the
         engine raises a knockback_decision pending_decision after a hit
         from a unit with Knockback ≥ 1. The handler in EffectRegistry
         (_register_knockback_generic) routes the chosen distance to
         Movement.force_push BEFORE Combat.apply_damage. Reusable for any
         "push up to N inches" prompt by setting max_inches via the
         pending decision context. Blueish accent distinguishes it from
         Swift Reaction's red-orange. -->
    <Panel id="engineKnockback"
        height="260"
        width="320"
        rectAlignment="UpperRight"
        offsetXY="-10 -570"
        color="#1a1a2aEE"
        outline="#4a8acc"
        padding="8"
        active="false">
        <VerticalLayout spacing="6">
            <Text id="engineKnockbackTitle"
                text="KNOCKBACK"
                color="#80B0FF"
                fontSize="14"
                fontStyle="Bold"
                alignment="MiddleCenter"
                preferredHeight="22" />
            <Button id="engineKnockbackBtn0"
                text="Decline"
                onClick="onKnockbackBtn0Click"
                textColor="#FFFFFF"
                colors="#4a4a4a|#6a6a6a|#3a3a3a|#4a4a4a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineKnockbackBtn1"
                text="1&quot;"
                onClick="onKnockbackBtn1Click"
                textColor="#FFFFFF"
                colors="#2a4a6a|#4a6a8a|#1a3a5a|#2a4a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineKnockbackBtn2"
                text="2&quot;"
                onClick="onKnockbackBtn2Click"
                textColor="#FFFFFF"
                colors="#2a4a6a|#4a6a8a|#1a3a5a|#2a4a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineKnockbackBtn3"
                text="3&quot;"
                onClick="onKnockbackBtn3Click"
                textColor="#FFFFFF"
                colors="#2a4a6a|#4a6a8a|#1a3a5a|#2a4a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineKnockbackBtn4"
                text="4&quot;"
                onClick="onKnockbackBtn4Click"
                textColor="#FFFFFF"
                colors="#2a4a6a|#4a6a8a|#1a3a5a|#2a4a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
            <Button id="engineKnockbackBtn5"
                text="5&quot;"
                onClick="onKnockbackBtn5Click"
                textColor="#FFFFFF"
                colors="#2a4a6a|#4a6a8a|#1a3a5a|#2a4a6a88"
                fontStyle="Bold"
                fontSize="13"
                preferredHeight="30"
                active="false" />
        </VerticalLayout>
    </Panel>
</Panel>

<!-- S81 (BOT-b): the engine's own game-mode button, "Clash vs Bot". The main
     menu is the mod author's XML, so this sits OUTSIDE it, directly below its
     button column (mainMenu is 500x550 at MiddleCenter, offset 0 100, so its
     bottom edge is 175 below centre), and is shown and hidden with it by
     UI_Engine.set_vs_bot_menu. Visible from load, like the menu itself.
     S87 (M4): a title line and three start buttons, Easy / Normal / Hard.
     Normal keeps the S81 id and is drawn brightest (the default).
     S156 (stage 2 S-D, owner decision 7): Normal now starts the bot that was
     Hard (setupVsBotHard, level key hard) and Hard pairs a chat agent for
     Blue (setupVsAgent, lua/agent_link.lua). The ids stay.
     The panel grew from 58 to 100 high and moved from offset -208 to -229,
     so its top edge stays at -179, just under mainMenu.
     S95 (release, Stage B): a "Rules engine" switch row on top, with an About
     button beside it. The vs-bot block below it shows only while the switch
     is ON. UI_Engine.set_engine_switch paints the switch and sets the height
     and offset: 48 high at offset -203 when OFF (switch row alone), 190 high
     at offset -274 when ON (S99: a Tutorial button under the three levels; it
     was 142 at -250). Both keep the top edge at -179. Declared here in
     the OFF state, the default (ruling R-3).
     ASCII only, and no double hyphen in this comment. -->
<Panel id="engineVsBotMenu"
    height="48"
    width="476"
    rectAlignment="MiddleCenter"
    offsetXY="0 -203"
    color="#211e1fCC"
    outline="#5b4f5299"
    padding="4"
    active="false">
    <VerticalLayout spacing="4" childForceExpandHeight="false">
        <HorizontalLayout id="engineSwitchRow" spacing="6" preferredHeight="40" childForceExpandWidth="false">
            <Button id="engineSwitchBtn"
                text="Rules engine: OFF"
                tooltip="OFF: the official mod, as always. ON: Clash runs on the rules engine, with bots."
                onClick="onEngineSwitchToggle"
                textColor="#C8C0B8"
                colors="#4A4446|#5E5759|#3A3537|#4A444688"
                fontStyle="Bold"
                fontSize="20"
                preferredWidth="380" />
            <Button id="engineAboutBtn"
                text="About"
                tooltip="What the rules engine is, and how to use it"
                onClick="onEngineAboutOpen"
                textColor="#E8E0D0"
                colors="#4A4446|#5E5759|#3A3537|#4A444688"
                fontStyle="Bold"
                fontSize="17"
                preferredWidth="80" />
        </HorizontalLayout>
        <VerticalLayout id="engineVsBotBlock"
            spacing="4"
            childForceExpandHeight="false"
            preferredHeight="162"
            active="false">
        <Text id="engineVsBotMenuTitle"
            text="Clash vs Bot (you are Red)"
            color="#E8E0D0"
            fontStyle="Bold"
            fontSize="22"
            alignment="MiddleCenter"
            preferredHeight="38" />
        <HorizontalLayout spacing="6" preferredHeight="48">
            <Button id="engineVsBotEasyBtn"
                text="Easy"
                tooltip="Makes mistakes; never counters your spells"
                onClick="setupVsBotEasy"
                textColor="Black"
                colors="#3A6E9E|#5582B8|#2C5A84|#3A6E9E88"
                fontStyle="Bold"
                fontSize="22" />
            <Button id="engineVsBotMenuBtn"
                text="Normal"
                tooltip="The standard bot: weighs exact odds, mastery and husks"
                onClick="setupVsBotHard"
                textColor="Black"
                colors="#3A6E9E|#5582B8|#2C5A84|#3A6E9E88"
                fontStyle="Bold"
                fontSize="22" />
            <Button id="engineVsBotHardBtn"
                text="Hard"
                tooltip="Play against Claude: pair the Claude desktop app with the code it shows"
                onClick="setupVsAgent"
                textColor="Black"
                colors="#6AA8F0|#8CC0FF|#4C8AC8|#6AA8F088"
                fontStyle="Bold"
                fontSize="24" />
        </HorizontalLayout>
        <Text id="engineVsBotHardNote"
            text="Hard: play against Claude (needs the Claude desktop app, 2 min setup)"
            color="#F0C85A"
            fontSize="13"
            alignment="MiddleCenter"
            preferredHeight="20" />
        <Button id="engineTutorialBtn"
            text="Tutorial: a guided first game"
            tooltip="Learn to play: a game against the Easy bot with a tip for every step"
            onClick="setupTutorial"
            textColor="Black"
            colors="#7FB069|#9AC985|#628C50|#7FB06988"
            fontStyle="Bold"
            fontSize="20"
            preferredHeight="44" />
        </VerticalLayout>
    </VerticalLayout>
</Panel>

<!-- 2026-12-11 (owner): the landing menu. It covers the mod's mainMenu and
     takes the place of the engine's vs-bot panel: only what the engine runs
     is offered (Learn to play, Play vs Friend, Play vs Bot, Deck Analyser;
     then Easy, Normal and Hard). Shown and hidden with the mod menu (UI_Engine.set_vs_bot_menu).
     Every card reads without its picture: the words sit on a dark strip.
     Declared before the agent pairing panel, which draws over it.
     ASCII only, and no double hyphen in this comment. -->
<Panel id="engineLanding"
    width="1180"
    height="780"
    rectAlignment="MiddleCenter"
    offsetXY="0 0"
    color="#141012F5"
    outline="#5b4f52"
    outlineSize="2 2"
    showAnimation="FadeIn"
    hideAnimation="FadeOut"
    animationDuration="0.25"
    active="true">
    <Text text="MALEDICTION" color="#E8E0D0" fontStyle="Bold" fontSize="46"
        rectAlignment="UpperCenter" offsetXY="0 -22" height="60" alignment="MiddleCenter" />
    <Text id="engineLandingSub" text="Rules Engine (fanmade): choose how to play" color="#A09890" fontSize="18"
        rectAlignment="UpperCenter" offsetXY="0 -80" height="26" alignment="MiddleCenter" />
    <Panel id="engineLandingHome" active="true">
        <Panel id="engineLandingLearn" width="262" height="360" rectAlignment="MiddleCenter" offsetXY="-420 -20">
            <Image image="engineMenu_learn" raycastTarget="false" />
            <Panel rectAlignment="LowerCenter" width="254" height="104" offsetXY="0 4" color="#141012E6"
                raycastTarget="false">
                <Text text="LEARN TO PLAY" color="#F0C85A" fontStyle="Bold" fontSize="24"
                    rectAlignment="UpperCenter" offsetXY="0 -14" height="36" alignment="MiddleCenter" />
                <Text text="Step-by-step lessons, or a guided first game" color="#E8E0D0" fontSize="14"
                    rectAlignment="LowerCenter" offsetXY="0 10" width="240" height="44" alignment="MiddleCenter"
                    horizontalOverflow="Wrap" />
            </Panel>
            <Button id="engineLandingLearnBtn" onClick="onLandingLearn"
                tooltip="Lessons that show you each step, or a guided game against the Easy bot"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <Panel id="engineLandingFriend" width="262" height="360" rectAlignment="MiddleCenter" offsetXY="-140 -20">
            <Image image="engineMenu_friend" raycastTarget="false" />
            <Panel rectAlignment="LowerCenter" width="254" height="104" offsetXY="0 4" color="#141012E6"
                raycastTarget="false">
                <Text text="PLAY VS FRIEND" color="#F0C85A" fontStyle="Bold" fontSize="24"
                    rectAlignment="UpperCenter" offsetXY="0 -14" height="36" alignment="MiddleCenter" />
                <Text text="1v1 Clash: on one screen or online" color="#E8E0D0" fontSize="14"
                    rectAlignment="LowerCenter" offsetXY="0 10" width="240" height="44" alignment="MiddleCenter"
                    horizontalOverflow="Wrap" />
            </Panel>
            <Button id="engineLandingFriendBtn" onClick="onLandingFriend" tooltip="A 1v1 Clash game for two players"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <Panel id="engineLandingBot" width="262" height="360" rectAlignment="MiddleCenter" offsetXY="140 -20">
            <Image image="engineMenu_bot" raycastTarget="false" />
            <Panel rectAlignment="LowerCenter" width="254" height="104" offsetXY="0 4" color="#141012E6"
                raycastTarget="false">
                <Text text="PLAY VS BOT" color="#F0C85A" fontStyle="Bold" fontSize="24"
                    rectAlignment="UpperCenter" offsetXY="0 -14" height="36" alignment="MiddleCenter" />
                <Text text="Easy, Normal, or Hard (Claude)" color="#E8E0D0" fontSize="14"
                    rectAlignment="LowerCenter" offsetXY="0 10" width="240" height="44" alignment="MiddleCenter"
                    horizontalOverflow="Wrap" />
            </Panel>
            <Button id="engineLandingBotBtn" onClick="onLandingBots" tooltip="Choose an opponent: Easy, Normal or Hard"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <!-- S353: the Deck Analyser card. Its picture is the one place to drop the real art in: the image
             attribute of engineLandingAnalyserArt (a registered asset; for now the Hard level card's). -->
        <Panel id="engineLandingAnalyser" width="262" height="360" rectAlignment="MiddleCenter" offsetXY="420 -20">
            <Panel id="engineLandingAnalyserBg" color="#141012F2" outline="#F0C85A00" outlineSize="2 2"
                raycastTarget="false" />
            <Image id="engineLandingAnalyserArt" image="engineMenu_workshop" width="210" height="210"
                rectAlignment="UpperCenter" offsetXY="0 -22" preserveAspect="true" raycastTarget="false" />
            <Panel rectAlignment="LowerCenter" width="254" height="104" offsetXY="0 4" color="#141012E6"
                raycastTarget="false">
                <Text text="DECK WORKSHOP" color="#F0C85A" fontStyle="Bold" fontSize="24"
                    rectAlignment="UpperCenter" offsetXY="0 -14" height="36" alignment="MiddleCenter" />
                <Text text="Build, Analyse, Battle-test Decks vs AI" color="#E8E0D0" fontSize="13"
                    rectAlignment="LowerCenter" offsetXY="0 10" width="240" height="44" alignment="MiddleCenter"
                    horizontalOverflow="Wrap" />
            </Panel>
            <Button id="engineLandingAnalyserBtn" onClick="onLandingAnalyser"
                onMouseEnter="onLandingAnalyserEnter" onMouseExit="onLandingAnalyserExit"
                tooltip="Build a deck, see it beside a counter deck, and test it (with or without Claude paired)"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
    </Panel>
    <Panel id="engineLandingBots" active="false">
        <Panel id="engineLandingEasy" width="320" height="400" rectAlignment="MiddleCenter" offsetXY="-360 -20">
            <Panel color="#1E191BF2" raycastTarget="false" />
            <Image image="engineMenu_easy" width="230" height="230" rectAlignment="UpperCenter" offsetXY="0 -28"
                raycastTarget="false" />
            <Panel rectAlignment="LowerCenter" width="312" height="112" offsetXY="0 4" color="#141012E6"
                raycastTarget="false">
                <Text text="EASY" color="#F0C85A" fontStyle="Bold" fontSize="27"
                    rectAlignment="UpperCenter" offsetXY="0 -14" height="36" alignment="MiddleCenter" />
                <Text text="Makes mistakes; never counters your spells" color="#E8E0D0" fontSize="15"
                    rectAlignment="LowerCenter" offsetXY="0 12" height="44" alignment="MiddleCenter" />
            </Panel>
            <Button id="engineLandingEasyBtn" onClick="setupVsBotEasy" tooltip="Start a game against the Easy bot"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <Panel id="engineLandingNormal" width="320" height="400" rectAlignment="MiddleCenter" offsetXY="0 -20">
            <Panel color="#1E191BF2" raycastTarget="false" />
            <Image image="engineMenu_normal" width="230" height="230" rectAlignment="UpperCenter" offsetXY="0 -28"
                raycastTarget="false" />
            <Panel rectAlignment="LowerCenter" width="312" height="112" offsetXY="0 4" color="#141012E6"
                raycastTarget="false">
                <Text text="NORMAL" color="#F0C85A" fontStyle="Bold" fontSize="27"
                    rectAlignment="UpperCenter" offsetXY="0 -14" height="36" alignment="MiddleCenter" />
                <Text text="Weighs exact odds, mastery and husks" color="#E8E0D0" fontSize="15"
                    rectAlignment="LowerCenter" offsetXY="0 12" height="44" alignment="MiddleCenter" />
            </Panel>
            <Button id="engineLandingNormalBtn" onClick="setupVsBotHard" tooltip="Start a game against the Normal bot"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <Panel id="engineLandingHard" width="320" height="400" rectAlignment="MiddleCenter" offsetXY="360 -20">
            <Panel color="#2A2416F2" outline="#F0C85A" outlineSize="3 3" raycastTarget="false" />
            <Image image="engineMenu_hard" width="230" height="230" rectAlignment="UpperCenter" offsetXY="0 -28"
                raycastTarget="false" />
            <Panel rectAlignment="LowerCenter" width="312" height="112" offsetXY="0 4" color="#141012E6"
                raycastTarget="false">
                <Text text="HARD: CLAUDE" color="#F0C85A" fontStyle="Bold" fontSize="27"
                    rectAlignment="UpperCenter" offsetXY="0 -14" height="36" alignment="MiddleCenter" />
                <Text text="Plays through the Claude desktop app" color="#E8E0D0" fontSize="15"
                    rectAlignment="LowerCenter" offsetXY="0 12" height="44" alignment="MiddleCenter" />
            </Panel>
            <Button id="engineLandingHardBtn" onClick="setupVsAgent"
                tooltip="Play against Claude: pair the Claude desktop app with the code it shows"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <Button id="engineLandingBackBtn" text="Back" onClick="onLandingHome"
            rectAlignment="UpperLeft" offsetXY="24 -24" width="110" height="40"
            textColor="#E8E0D0" colors="#4A4446|#5E5759|#3A3537|#4A444688" fontStyle="Bold" fontSize="18" />
    </Panel>
    <!-- S244: the Learn page. Two text cards (no pictures) and Back. -->
    <Panel id="engineLandingLearnPage" active="false">
        <Panel id="engineLandingLessons" width="420" height="300" rectAlignment="MiddleCenter" offsetXY="-230 -20"
            color="#2A2416F2" outline="#F0C85A" outlineSize="3 3">
            <Text text="LESSONS" color="#F0C85A" fontStyle="Bold" fontSize="30"
                rectAlignment="UpperCenter" offsetXY="0 -34" height="40" alignment="MiddleCenter"
                raycastTarget="false" />
            <Text text="Start here" color="#F0C85A" fontSize="18"
                rectAlignment="UpperCenter" offsetXY="0 -76" height="26" alignment="MiddleCenter"
                raycastTarget="false" />
            <Text text="Short chapters on a prepared table. An arrow shows what to do next, one step at a time."
                color="#E8E0D0" fontSize="17" rectAlignment="LowerCenter" offsetXY="0 40" width="360" height="110"
                alignment="MiddleCenter" horizontalOverflow="Wrap" raycastTarget="false" />
            <Button id="engineLandingLessonsBtn" onClick="onLandingLessons"
                tooltip="Learn the table and the game in short chapters"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <Panel id="engineLandingGuided" width="420" height="300" rectAlignment="MiddleCenter" offsetXY="230 -20"
            color="#1E191BF2" outline="#5b4f52" outlineSize="2 2">
            <Text text="GUIDED FIRST GAME" color="#F0C85A" fontStyle="Bold" fontSize="30"
                rectAlignment="UpperCenter" offsetXY="0 -34" height="40" alignment="MiddleCenter"
                raycastTarget="false" />
            <Text text="For players who know the basics" color="#A09890" fontSize="18"
                rectAlignment="UpperCenter" offsetXY="0 -76" height="26" alignment="MiddleCenter"
                raycastTarget="false" />
            <Text text="A whole game against the Easy bot, with a tip for every step."
                color="#E8E0D0" fontSize="17" rectAlignment="LowerCenter" offsetXY="0 40" width="360" height="110"
                alignment="MiddleCenter" horizontalOverflow="Wrap" raycastTarget="false" />
            <Button id="engineLandingGuidedBtn" onClick="onLandingGuided"
                tooltip="A game against the Easy bot with a tip for every step"
                colors="#FFFFFF00|#F0C85A14|#F0C85A38|#FFFFFF00" />
        </Panel>
        <Button id="engineLandingLearnBackBtn" text="Back" onClick="onLandingHome"
            rectAlignment="UpperLeft" offsetXY="24 -24" width="110" height="40"
            textColor="#E8E0D0" colors="#4A4446|#5E5759|#3A3537|#4A444688" fontStyle="Bold" fontSize="18" />
    </Panel>
    <Text id="engineLandingFoot" text="New: Nar'Tak Bluebane and Mad Jonru, Starving Maw" color="#A09890"
        fontSize="15" rectAlignment="LowerCenter" offsetXY="0 22" height="24" alignment="MiddleCenter" />
    <Button id="engineLandingMusicBtn" text="Music: on" onClick="onLandingMusic"
        tooltip="The menu music, on or off (for everyone at the table)"
        rectAlignment="LowerLeft" offsetXY="24 16" width="130" height="36"
        textColor="#E8E0D0" colors="#4A4446|#5E5759|#3A3537|#4A444688" fontStyle="Bold" fontSize="16" />
    <Button id="engineLandingAboutBtn" text="About" onClick="onEngineAboutOpen"
        tooltip="What the rules engine is, and how to use it"
        rectAlignment="LowerRight" offsetXY="-24 16" width="100" height="36"
        textColor="#E8E0D0" colors="#4A4446|#5E5759|#3A3537|#4A444688" fontStyle="Bold" fontSize="16" />
    <!-- S420: the Deck Workshop card's question while no agent is paired (UI_Engine.show_workshop_ask): pair with
         Claude, or continue without. Over the whole menu; a click beside the card closes it. -->
    <Panel id="engineLandingWorkshopAsk" active="false">
        <Button id="engineLandingWorkshopAskShade" onClick="onLandingWorkshopAskClose" text=""
            colors="#0A080AC0|#0A080AC0|#0A080AC0|#0A080AC0" />
        <Panel width="560" height="250" rectAlignment="MiddleCenter" color="#141012FA" outline="#F0C85A"
            outlineSize="2 2">
            <Text text="Deck Workshop" color="#F0C85A" fontStyle="Bold" fontSize="26"
                rectAlignment="UpperCenter" offsetXY="0 -18" height="36" alignment="MiddleCenter"
                raycastTarget="false" />
            <Text id="engineLandingWorkshopAskText"
    text="Pair with Claude for the AI analysis, a counter deck built against yours, and a test game vs Hard?"
                color="#E8E0D0" fontSize="17" rectAlignment="UpperCenter" offsetXY="0 -62" width="500" height="58"
                alignment="MiddleCenter" horizontalOverflow="Wrap" raycastTarget="false" />
            <Button id="engineLandingWorkshopPairBtn" text="Pair with Claude" onClick="onLandingWorkshopPair"
                rectAlignment="LowerCenter" offsetXY="-125 58" width="230" height="44" fontSize="18" fontStyle="Bold"
                textColor="#1A1410" colors="#F0C85A|#FFD97A|#C9A23A|#F0C85A66" />
            <Button id="engineLandingWorkshopWithoutBtn" text="Continue without" onClick="onLandingWorkshopWithout"
                rectAlignment="LowerCenter" offsetXY="125 58" width="230" height="44" fontSize="18" fontStyle="Bold"
                textColor="#E8E0D0" colors="#4A4446|#5E5759|#3A3537|#4A444688" />
            <Text text="You can pair later from inside the Workshop." color="#A09890" fontSize="14"
                rectAlignment="LowerCenter" offsetXY="0 18" height="24" alignment="MiddleCenter"
                raycastTarget="false" />
        </Panel>
    </Panel>
</Panel>

<!-- S99: the Tutorial's tips panel. Upper left, clear of the HUD (upper
     right), the chat (lower left) and the hand (bottom). Hidden until the
     Tutorial button starts a guided game; Tutorial.paint writes the title and
     the body. ASCII only, and no double hyphen in this comment. -->
<Panel id="engineTutorialPanel"
    width="430"
    height="330"
    rectAlignment="UpperLeft"
    offsetXY="56 -70"
    color="#211e1fE6"
    outline="#7FB069"
    outlineSize="2 2"
    padding="12 12 10 10"
    active="false">
    <VerticalLayout spacing="6" childForceExpandHeight="false">
        <HorizontalLayout preferredHeight="30" childForceExpandWidth="false" spacing="6">
            <Text id="engineTutorialTitle"
                text="Tutorial"
                color="#9AC985"
                fontStyle="Bold"
                fontSize="21"
                alignment="MiddleLeft"
                preferredWidth="300" />
            <Button id="engineTutorialHideBtn"
                text="Hide tips"
                tooltip="Hide this panel. The game goes on"
                onClick="onTutorialHide"
                textColor="#E8E0D0"
                colors="#4A4446|#5E5759|#3A3537|#4A444688"
                fontSize="14"
                preferredWidth="96" />
        </HorizontalLayout>
        <Text id="engineTutorialBody"
            text=""
            color="#E8E0D0"
            fontSize="16"
            alignment="UpperLeft"
            horizontalOverflow="Wrap"
            verticalOverflow="Overflow"
            preferredHeight="270" />
    </VerticalLayout>
</Panel>

<!-- S244 / S245: the Lesson panel, one column on the left: the current
     step (what to do, with a picture of the input and Back / Skip / Next),
     then the foldable step list, the chapters and the controls. Hidden until
     a lesson starts; Lesson.paint writes the texts. It starts 172 px in:
     the tool column of Tabletop Simulator 2.0 is 160 px wide with its
     labels (it was 48). S251: under the header, the turn banner (WATCH
     while the lesson plays a part, YOUR TURN when the player acts; shown
     folded too; Lesson.paint_turn). ASCII only, and no double hyphen in this
     comment. -->
<Panel id="engineLessonPanel"
    width="370"
    height="508"
    rectAlignment="UpperLeft"
    offsetXY="172 -66"
    color="#17141AF0"
    outline="#8A7440"
    outlineSize="1 1"
    active="false">
    <Text text="LESSON" color="#C9A443" fontStyle="Bold" fontSize="13"
        rectAlignment="UpperLeft" offsetXY="14 -6" width="60" height="24" alignment="MiddleLeft" />
    <Text id="engineLessonChapterTitle" text="" color="#E8E0D0" fontStyle="Bold" fontSize="14"
        rectAlignment="UpperLeft" offsetXY="76 -6" width="216" height="24" alignment="MiddleLeft" />
    <Button id="engineLessonFoldBtn" text="Fold" onClick="onLessonFold" tooltip="Fold or unfold this panel"
        tooltipPosition="Below"
        rectAlignment="UpperRight" offsetXY="-8 -6" width="62" height="24" fontSize="12"
            textColor="#D8D0C0" colors="#37323A|#4A444E|#2A262C|#37323A88" />
    <Panel id="engineLessonTurn" rectAlignment="UpperLeft" offsetXY="8 -36" width="354" height="34"
        color="#F0C85A" active="false">
        <Text id="engineLessonTurnLabel" text="" color="#141012" fontStyle="Bold" fontSize="15"
            rectAlignment="MiddleLeft" offsetXY="10 0" width="116" height="30" alignment="MiddleLeft" />
        <Text id="engineLessonTurnText" text="" color="#141012" fontSize="12"
            rectAlignment="MiddleLeft" offsetXY="128 0" width="220" height="32" alignment="MiddleLeft"
            horizontalOverflow="Wrap" verticalOverflow="Overflow" />
    </Panel>
    <Panel id="engineLessonCaption" rectAlignment="UpperLeft" offsetXY="8 -74" width="354" height="196"
        color="#231F27" outline="#F0C85A" outlineSize="1 1">
        <Panel id="engineLessonInput" rectAlignment="UpperLeft" offsetXY="8 -8" width="62" height="74"
            active="false">
            <Panel id="engineLessonMouse" rectAlignment="UpperCenter" offsetXY="0 0" width="36" height="52"
                color="#2A2628" outline="#D8D0C0" outlineSize="1 1">
                <Panel id="engineLessonMouseL" rectAlignment="UpperLeft" offsetXY="2 -2" width="15" height="21"
                    color="#7A7476" />
                <Panel id="engineLessonMouseR" rectAlignment="UpperRight" offsetXY="-2 -2" width="15" height="21"
                    color="#7A7476" />
                <Panel id="engineLessonMouseW" rectAlignment="UpperCenter" offsetXY="0 -5" width="6" height="13"
                    color="#141012" />
            </Panel>
            <Panel id="engineLessonKeyBox" rectAlignment="UpperCenter" offsetXY="0 -4" width="54" height="44"
                color="#F0C85A" outline="#D8D0C0" outlineSize="1 1" active="false">
                <Text id="engineLessonKey" text="R" color="#141012" fontStyle="Bold" fontSize="24" />
            </Panel>
            <Text id="engineLessonInputLabel" text="" color="#C9A443" fontStyle="Bold" fontSize="11"
                rectAlignment="LowerCenter" offsetXY="0 0" width="70" height="18" alignment="MiddleCenter" />
        </Panel>
        <Text id="engineLessonCaptionTitle" text="Lesson" color="#F0C85A" fontStyle="Bold" fontSize="18"
            rectAlignment="UpperLeft" offsetXY="80 -8" width="264" height="26" alignment="MiddleLeft" />
        <Text id="engineLessonCaptionBody" text="" color="#F4EEE2" fontSize="15"
            rectAlignment="UpperLeft" offsetXY="80 -36" width="264" height="96" alignment="UpperLeft"
            horizontalOverflow="Wrap" verticalOverflow="Overflow" />
        <Panel id="engineLessonLoad" rectAlignment="UpperLeft" offsetXY="80 -94" width="264" height="40"
            active="false">
            <Text id="engineLessonLoadText" text="Loading: 0%" color="#9CD0FF" fontStyle="Bold" fontSize="13"
                rectAlignment="UpperLeft" offsetXY="0 0" width="264" height="18" alignment="MiddleLeft" />
            <Panel rectAlignment="LowerLeft" offsetXY="0 4" width="264" height="14" color="#141012"
                outline="#6FA8E8" outlineSize="1 1">
                <Panel id="engineLessonLoadFill" rectAlignment="MiddleLeft" offsetXY="0 0" width="2" height="12"
                    color="#2F6FB5" />
            </Panel>
        </Panel>
        <Text id="engineLessonNote" text="" color="#9CD0FF" fontSize="13" fontStyle="Italic"
            rectAlignment="LowerLeft" offsetXY="10 40" width="336" height="20" alignment="MiddleLeft"
            horizontalOverflow="Wrap" verticalOverflow="Overflow" />
        <Button id="engineLessonBackBtn" text="Back" onClick="onLessonBack"
            tooltip="Go back one step" tooltipPosition="Below"
            rectAlignment="LowerLeft" offsetXY="8 8" width="70" height="28" fontSize="13"
            textColor="#D8D0C0" colors="#37323A|#4A444E|#2A262C|#37323A88" />
        <Button id="engineLessonSkipBtn" text="Skip step" onClick="onLessonSkip"
            tooltip="Do this step for me and go on" tooltipPosition="Below"
            rectAlignment="LowerLeft" offsetXY="84 8" width="92" height="28" fontSize="13"
            textColor="#D8D0C0" colors="#37323A|#4A444E|#2A262C|#37323A88" />
        <Button id="engineLessonNextBtn" text="Next" onClick="onLessonNext"
            rectAlignment="LowerRight" offsetXY="-8 8" width="150" height="28" fontSize="14" fontStyle="Bold"
            textColor="#141012" colors="#F0C85A|#F6D77E|#C9A443|#F0C85A88" active="false" />
    </Panel>
    <Panel id="engineLessonBody" rectAlignment="UpperLeft" offsetXY="0 -278" width="370" height="226">
        <Text id="engineLessonStep1" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 0" width="342" height="18" alignment="MiddleLeft" />
        <Text id="engineLessonStep2" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 -18" width="342" height="18" alignment="MiddleLeft" />
        <Text id="engineLessonStep3" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 -36" width="342" height="18" alignment="MiddleLeft" />
        <Text id="engineLessonStep4" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 -54" width="342" height="18" alignment="MiddleLeft" />
        <Text id="engineLessonStep5" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 -72" width="342" height="18" alignment="MiddleLeft" />
        <Text id="engineLessonStep6" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 -90" width="342" height="18" alignment="MiddleLeft" />
        <Text id="engineLessonStep7" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 -108" width="342" height="18" alignment="MiddleLeft" />
        <Text id="engineLessonStep8" text="" color="#B8B0A4" fontSize="13"
            rectAlignment="UpperLeft" offsetXY="14 -126" width="342" height="18" alignment="MiddleLeft" />
        <HorizontalLayout rectAlignment="LowerLeft" offsetXY="10 42" width="350" height="26" spacing="3"
            childForceExpandWidth="true">
            <Text text="Chapter" color="#9A9288" fontSize="12" alignment="MiddleLeft" preferredWidth="58" />
            <Button id="engineLessonCh0" text="0" onClick="onLessonCh0" fontSize="13"
                fontStyle="Bold" tooltip="The table" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
            <Button id="engineLessonCh1" text="1" onClick="onLessonCh1" fontSize="13"
                fontStyle="Bold" tooltip="Setup" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
            <Button id="engineLessonCh2" text="2" onClick="onLessonCh2" fontSize="13"
                fontStyle="Bold" tooltip="Deploy" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
            <Button id="engineLessonCh3" text="3" onClick="onLessonCh3" fontSize="13"
                fontStyle="Bold" tooltip="Your activation" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
            <Button id="engineLessonCh4" text="4" onClick="onLessonCh4" fontSize="13"
                fontStyle="Bold" tooltip="Charge and position" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
            <Button id="engineLessonCh5" text="5" onClick="onLessonCh5" fontSize="13"
                fontStyle="Bold" tooltip="Cards" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
            <Button id="engineLessonCh6" text="6" onClick="onLessonCh6" fontSize="13"
                fontStyle="Bold" tooltip="End of round" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
            <Button id="engineLessonCh7" text="7" onClick="onLessonCh7" fontSize="13"
                fontStyle="Bold" tooltip="Your first game" tooltipPosition="Below"
                textColor="#D8D0C0" colors="#2A262C|#4A444E|#37323A|#2A262C88" />
        </HorizontalLayout>
        <Button id="engineLessonReplayBtn" text="Replay chapter" onClick="onLessonReplay"
            tooltip="Set the table up again and start this chapter over" tooltipPosition="Above"
            rectAlignment="LowerLeft" offsetXY="10 8" width="124" height="26" fontSize="12"
            textColor="#D8D0C0" colors="#37323A|#4A444E|#2A262C|#37323A88" />
        <Button id="engineLessonVoiceBtn" text="Voice: on" onClick="onLessonVoice" tooltip="The spoken captions"
            tooltipPosition="Above"
            rectAlignment="LowerCenter" offsetXY="22 8" width="96" height="26" fontSize="12"
            textColor="#D8D0C0" colors="#37323A|#4A444E|#2A262C|#37323A88" />
        <Button id="engineLessonExitBtn" text="Leave lesson" onClick="onLessonExit"
            tooltip="End the lesson; the game goes on against the Easy bot" tooltipPosition="Above"
            rectAlignment="LowerRight" offsetXY="-10 8" width="114" height="26" fontSize="12"
            textColor="#D8D0C0" colors="#37323A|#4A444E|#2A262C|#37323A88" />
    </Panel>
</Panel>

<Panel id="engineLessonOffer"
    width="560"
    height="180"
    rectAlignment="MiddleCenter"
    offsetXY="0 120"
    color="#141012F5"
    outline="#F0C85A"
    outlineSize="2 2"
    active="false">
    <Text id="engineLessonOfferText" text="" color="#F4EEE2" fontSize="20"
        rectAlignment="UpperCenter" offsetXY="0 -18" width="500" height="80" alignment="MiddleCenter"
        horizontalOverflow="Wrap" />
    <Button id="engineLessonOfferBtn1" text="Continue" onClick="onLessonOffer1"
        rectAlignment="LowerCenter" offsetXY="-130 18" width="230" height="46"
        textColor="#141012" colors="#F0C85A|#F6D77E|#C9A443|#F0C85A88" fontStyle="Bold" fontSize="17" />
    <Button id="engineLessonOfferBtn2" text="Play on" onClick="onLessonOffer2"
        rectAlignment="LowerCenter" offsetXY="130 18" width="230" height="46"
        textColor="#E8E0D0" colors="#4A4446|#5E5759|#3A3537|#4A444688" fontStyle="Bold" fontSize="17" />
</Panel>

<!-- S95 (release, Stage B): About the engine. A centred panel over the main
     menu, opened by engineAboutBtn and closed by its own Close button. The
     body text is UI_Engine.ABOUT_TEXT, written into engineAboutText when the
     panel opens. Declared after the vs-bot panel so it draws on top of the
     mod menu. ASCII only, and no double hyphen in this comment. -->
<Panel id="engineAboutPanel"
    width="600"
    height="470"
    rectAlignment="MiddleCenter"
    offsetXY="0 40"
    color="#211e1fF2"
    outline="#5b4f52"
    outlineSize="2 2"
    allowDragging="true"
    returnToOriginalPositionWhenReleased="false"
    active="false">
    <VerticalLayout padding="14" spacing="8" childForceExpandHeight="false" childAlignment="UpperCenter">
        <Text id="engineAboutTitle"
            text="About the rules engine"
            color="#E8E0D0"
            fontStyle="Bold"
            fontSize="24"
            alignment="MiddleCenter"
            preferredHeight="36" />
        <VerticalScrollView id="engineAboutScroll"
            preferredHeight="334"
            verticalScrollbarVisibility="AutoHide"
            color="#00000033"
            scrollbarBackgroundColor="#66666655">
            <VerticalLayout height="640" padding="22 30 8 8" childForceExpandHeight="true">
                <Text id="engineAboutText"
                    text=""
                    color="#E8E0D0"
                    fontSize="17"
                    alignment="UpperLeft" />
            </VerticalLayout>
        </VerticalScrollView>
        <Button id="engineAboutCloseBtn"
            text="Close"
            onClick="onEngineAboutClose"
            textColor="Black"
            colors="#C9A23A|#E0BA52|#A8862C|#C9A23A88"
            fontStyle="Bold"
            fontSize="18"
            preferredHeight="44" />
    </VerticalLayout>
</Panel>

<!-- S156 (stage 2 S-D): the agent pairing panel, opened by the Hard button
     of the vs-Bot menu (setupVsAgent) and again after a reload of an agent
     game. A 6-digit code from the agent bridge; Pair sends it to the bridge
     on this computer (lua/agent_link.lua). Declared after the about panel so
     it draws over the mod menu. ASCII only, and no double hyphen here. -->
<Panel id="engineAgentPanel"
    width="520"
    height="340"
    rectAlignment="MiddleCenter"
    offsetXY="0 40"
    color="#211e1fF2"
    outline="#6AA8F0"
    outlineSize="2 2"
    allowDragging="true"
    returnToOriginalPositionWhenReleased="false"
    active="false">
    <VerticalLayout padding="14" spacing="8" childForceExpandHeight="false" childAlignment="UpperCenter">
        <Text id="engineAgentPanelTitle"
            text="Hard: Claude plays Blue"
            color="#E8E0D0"
            fontStyle="Bold"
            fontSize="22"
            alignment="MiddleCenter"
            preferredHeight="32" />
        <Text id="engineAgentPanelText"
            text="Start the agent bridge in your chat app and type the code it shows."
            color="#E8E0D0"
            fontSize="16"
            alignment="MiddleCenter"
            preferredHeight="42" />
        <Text id="engineAgentPanelPermission"
            text="Tabletop Simulator may ask you to allow this connection (Permissions, bottom left).
It goes only to the connector on this computer, for the agent."
            color="#B8AFA0"
            fontSize="13"
            alignment="MiddleCenter"
            horizontalOverflow="Wrap"
            preferredHeight="34" />
        <InputField id="engineAgentCodeInput"
            onValueChanged="onAgentCodeChanged"
            characterLimit="6"
            characterValidation="Integer"
            placeholder="6-digit code"
            fontSize="26"
            alignment="MiddleCenter"
            preferredHeight="44" />
        <Text id="engineAgentPanelReason"
            text=""
            color="#FFB060"
            fontSize="15"
            alignment="MiddleCenter"
            preferredHeight="24" />
        <HorizontalLayout spacing="8" preferredHeight="42">
            <Button id="engineAgentPairBtn"
                text="Pair"
                onClick="onAgentPair"
                textColor="Black"
                colors="#6AA8F0|#8CC0FF|#4C8AC8|#6AA8F088"
                fontStyle="Bold"
                fontSize="20" />
            <Button id="engineAgentCancelBtn"
                text="Cancel"
                onClick="onAgentCancel"
                textColor="#E8E0D0"
                colors="#4A4446|#5E5759|#3A3537|#4A444688"
                fontStyle="Bold"
                fontSize="18" />
        </HorizontalLayout>
        <HorizontalLayout preferredHeight="38" childForceExpandWidth="false" childAlignment="MiddleCenter">
            <Button id="engineAgentHelpBtn"
                text="Need help?"
                tooltip="Step by step: how to set up the Hard opponent"
                onClick="onAgentHelpToggle"
                textColor="Black"
                colors="#F0C85A|#FFD978|#C9A23A|#F0C85A88"
                fontStyle="Bold"
                fontSize="17"
                preferredWidth="240" />
        </HorizontalLayout>
        <VerticalLayout id="engineAgentHelp"
            spacing="5"
            childForceExpandHeight="false"
            preferredHeight="295"
            active="false">
            <Text text="1. Allow the connection: open Permissions (bottom left),
click Allow for This Mod. Tabletop Simulator asks once."
                color="#F0C85A" fontStyle="Bold" fontSize="15" alignment="MiddleLeft" preferredHeight="40" />
            <Text text="2. Download the connector. Copy this link into your browser:"
                color="#E8E0D0" fontSize="15" alignment="MiddleLeft" preferredHeight="22" />
            <InputField id="engineAgentHelpLink"
                text="https://github.com/rafaljanwojcik/malediction-engine/releases/latest"
                readOnly="true" textColor="#000000" fontSize="14" preferredHeight="30" />
            <Text text="3. Open malediction.mcpb with the Claude desktop app (on Windows: double-click
Install-on-Windows.cmd). Click Install, then quit Claude completely and start it again."
                color="#E8E0D0" fontSize="15" alignment="MiddleLeft" preferredHeight="60" />
            <Text text="4. In Claude, write:  Play Malediction with me in Tabletop Simulator"
                color="#E8E0D0" fontSize="15" alignment="MiddleLeft" preferredHeight="22" />
            <Text text="5. Claude writes a 6-digit code. Type it above and press Pair."
                color="#E8E0D0" fontSize="15" alignment="MiddleLeft" preferredHeight="22" />
            <Text text="A video of these steps:"
                color="#E8E0D0" fontSize="15" alignment="MiddleLeft" preferredHeight="22" />
            <InputField id="engineAgentHelpVideo"
                text="https://youtu.be/o2YHRmCs1BA?t=44"
                readOnly="true" textColor="#000000" fontSize="14" preferredHeight="30" />
        </VerticalLayout>
    </VerticalLayout>
</Panel>

<!-- S156 (stage 2 S-D, owner decision 3): the agent seems stuck. Shown after
     90 s with no answer (and by the HUD Blue toggle on an agent seat, as a
     confirm). Outside the decision slot, so it is reachable whatever prompt
     is up. Switch hands Blue to the built-in bot (Normal) for the rest of the
     game; Keep waiting hides it until 90 s later. Nothing ever answers for the
     agent by itself. ASCII only, and no double hyphen here. -->
<Panel id="engineAgentStuck"
    width="560"
    height="200"
    rectAlignment="MiddleCenter"
    offsetXY="0 160"
    color="#211e1fF2"
    outline="#FFB060"
    outlineSize="2 2"
    allowDragging="true"
    returnToOriginalPositionWhenReleased="false"
    active="false">
    <VerticalLayout padding="14" spacing="8" childForceExpandHeight="false" childAlignment="UpperCenter">
        <Text id="engineAgentStuckText"
            text=""
            color="#E8E0D0"
            fontSize="16"
            alignment="MiddleCenter"
            horizontalOverflow="Wrap"
            preferredHeight="110" />
        <HorizontalLayout spacing="8" preferredHeight="44">
            <Button id="engineAgentSwitchBtn"
                text="Switch to Normal"
                onClick="onAgentStuckSwitch"
                textColor="Black"
                colors="#C9A23A|#E0BA52|#A8862C|#C9A23A88"
                fontStyle="Bold"
                fontSize="18" />
            <Button id="engineAgentWaitBtn"
                text="Keep waiting"
                onClick="onAgentStuckWait"
                textColor="#E8E0D0"
                colors="#4A4446|#5E5759|#3A3537|#4A444688"
                fontStyle="Bold"
                fontSize="18" />
        </HorizontalLayout>
    </VerticalLayout>
</Panel>

<!-- S95 B2 (ruling R-9): confirm the hand-over to manual play. A centred
     panel of its own, like the About panel, rather than the enginePrompt
     confirm pattern: that pattern repaints the ONE prompt panel, which is
     showing the pending decision this confirm must not destroy if the player
     keeps the engine. Declared last so it draws over the HUD. The question
     text is written by onManualPlayClick (it names the round).
     ASCII only, and no double hyphen in this comment. -->
<Panel id="engineManualConfirm"
    width="560"
    height="210"
    rectAlignment="MiddleCenter"
    offsetXY="0 60"
    color="#211e1fF2"
    outline="#a08a4a"
    outlineSize="2 2"
    allowDragging="true"
    returnToOriginalPositionWhenReleased="false"
    active="false">
    <VerticalLayout padding="16" spacing="10" childForceExpandHeight="false" childAlignment="UpperCenter">
        <Text id="engineManualConfirmText"
            text=""
            color="#E8E0D0"
            fontSize="18"
            alignment="MiddleCenter"
            preferredHeight="110" />
        <HorizontalLayout spacing="12" preferredHeight="46" childForceExpandWidth="true">
            <Button id="engineManualConfirmYes"
                text="Switch to manual"
                onClick="onManualPlayConfirm"
                textColor="Black"
                colors="#C9A23A|#E0BA52|#A8862C|#C9A23A88"
                fontStyle="Bold"
                fontSize="18" />
            <Button id="engineManualConfirmNo"
                text="Keep the engine"
                onClick="onManualPlayCancel"
                textColor="#E8E0D0"
                colors="#4A4446|#5E5759|#3A3537|#4A444688"
                fontStyle="Bold"
                fontSize="18" />
        </HorizontalLayout>
    </VerticalLayout>
</Panel>
]]

-- ============================================================
-- Phase display names
-- ============================================================

local PHASE_NAMES = {
    setup = "SETUP",
    refresh = "REFRESH",
    deploy = "DEPLOY",
    action = "ACTION",
    end_phase = "END PHASE",
    game_over = "GAME OVER",
}

-- ============================================================
-- Hint text: next-step guidance shown below the phase tracker
-- ============================================================

local HINT_TEXTS = {
    -- `setup` is a TABLE, not a string: see SETUP_HINTS and _setup_hint below.
    -- UI_Engine.update goes through _phase_hint, which is what makes the two
    -- shapes interchangeable here.
    refresh = "Refreshing cards and units — initiative bid coming up",
    -- S193 (6.5): the steps have their own lines (UI_Engine.DEPLOY_HINTS); this
    -- one is between them (the deploy-order choice, a hand-over).
    deploy = "Deploying: stage unit cards, place their standees, then equip items",
    -- S244: the real controls (no Move / Attack buttons exist): Activate on the
    -- standee, drag it to move, Target on an enemy, the Charge button, cards
    -- dragged from the hand, End Activation on the HUD.
    action = "Click Activate on a unit. Drag it to move, click Target on an enemy to attack, "
        .. "or press Charge; drag a card to cast. Then End Activation",
    end_phase = "End-of-round effects are resolving — the next round will begin automatically",
    game_over = "The game has ended. Dismiss the overlay to review the final board",
}

-- ============================================================
-- C#8: the setup phase is not one situation.
--
-- Under the S25 Stage B order, `current_phase == "setup"` spans the
-- terrain-order roll, terrain placement, husk placement, TWO mulligans, the
-- setup bid, the bid winner's choice and the deployment corner. All of them
-- used to get one sentence -- "Load decks and select seekers, then click Start
-- the Game" -- which stops being true the moment the game starts. The
-- 2026-08-13 screenshot pass caught it live: the hint was still offering to
-- start a game that was already running, during terrain placement.
--
-- Each of these is ONE line in a 508px box (the panel shows a single 13px
-- line; see the XML comment above), pinned by ui_spec's "the setup hint fits
-- the hint panel" case, which measures the shipped strings rather than copies.
-- ============================================================
local SETUP_HINTS = {
    -- Nothing has started yet: this is the pre-game state, and the only one
    -- the old single string was ever right about.
    ready = "Load decks and select seekers, then click Start the Game in the prompt below",
    -- D2. The roll that decides who places terrain first (game_rules.md:73).
    terrain_order_roll = "Roll your d20 — the higher roll places terrain first",
    -- An UNLABELLED roll-off is the original setup-bid tiebreak; the label is
    -- what tells the two apart (see ROLL_OFF_STAKES and
    -- _show_setup_bid_tiebreak_roll, which make the same distinction).
    bid_tiebreak_roll = "Roll your d20 — the higher roll wins the tied setup bid",
    terrain = "Drag a terrain piece from your tray onto the battlefield, or click Skip rest",
    -- No "Skip rest": husks are not skippable, all four go down.
    husks = "Drag a husk from your tray onto the battlefield",
    mulligan = "Keep your opening hand, or mulligan to redraw one card fewer",
    setup_bid = "Drag a card face-down onto the battlefield to bid for the setup advantage",
    setup_bid_choice = "Choose initiative or the deployment corner — your opponent gets the other",
    deployment_zone_choice = "Click a corner of the battlefield to claim your deployment zone",
}

-- Setup decisions that map straight to a hint. The roll-off is absent on
-- purpose: it is two different situations wearing one decision type, split by
-- `context.label` in _setup_hint.
local SETUP_DECISION_HINTS = {
    setup_ready = SETUP_HINTS.ready,
    mulligan = SETUP_HINTS.mulligan,
    setup_bid = SETUP_HINTS.setup_bid,
    setup_bid_choice = SETUP_HINTS.setup_bid_choice,
    deployment_zone_choice = SETUP_HINTS.deployment_zone_choice,
}

---Which setup sub-state the player is actually in.
---
---🔴 ORDER MATTERS, AND IT IS DECISION FIRST, DROP CHANNEL SECOND.
---`State.placement.stage` is never consulted on its own, because it lies about
---readiness: `Placement.activate()` calls `reset()` and `set_terrain_count()`,
---BOTH of which write a terrain stage, and it does so BEFORE the asynchronous
---D2 terrain-order roll (placement.lua:1543-1549). So for the width of two
---physical d20 rolls the stage reads "terrain_1" while the drop channel is
---shut and the real situation is "roll your d20". A stage-first resolver tells
---the player to drag terrain that `Placement._refuse_drop` will send straight
---back -- the same mistake main.lua's `stage ~= "done"` drop gate made, which
---is why `Placement.drops_open()` exists.
---
---The stage is still read AFTER the channel says drops are live, but only to
---pick between terrain and husks -- by which point it is trustworthy.
---@return string
local function _setup_hint()
    local pending = State.pending_decision
    if pending then
        local direct = SETUP_DECISION_HINTS[pending.type]
        if direct then
            return direct
        end
        -- 2026-12-23: the agent's planning step names itself, never terrain.
        local link = rawget(_G, "AgentLink")
        if
            pending.type == "agent_plan"
            and State.is_remote
            and State.is_remote(pending.player_key)
            and type(link) == "table"
            and link.planning_heading
        then
            return link.planning_heading(pending.player_key)
        end
        if pending.type == "setup_bid_tiebreak_roll" then
            local label = pending.context and pending.context.label
            if label == "TERRAIN ORDER" then
                return SETUP_HINTS.terrain_order_roll
            end
            return SETUP_HINTS.bid_tiebreak_roll
        end
        -- Any other setup decision: fall through to the placement / ready
        -- answer rather than blanking the line.
    end
    if Placement and Placement.drops_open and Placement.drops_open() then
        local stage = State.placement and State.placement.stage
        -- S163 (live drive 1): the agent's placement turn is not an instruction
        -- to the human at the table ("Drag a terrain piece ... or click Skip
        -- rest" read as theirs): it names who is placing.
        local turn_pk = (State.placement and State.placement.turn == 2) and "player2" or "player1"
        if State.is_remote and State.is_remote(turn_pk) then
            local colour = (State.players[turn_pk] and State.players[turn_pk].color) or turn_pk
            return colour .. " (Agent) is placing " .. ((stage == "husks") and "a husk" or "terrain")
        end
        if stage == "husks" then
            return SETUP_HINTS.husks
        end
        return SETUP_HINTS.terrain
    end
    return SETUP_HINTS.ready
end

-- S193 (6.5): the deploy phase is three steps, and the old single line ("click
-- Pass in the prompt below") named none of them. Keyed on the pending decision
-- like SETUP_DECISION_HINTS; anything else in the deploy phase (the deploy-order
-- choice, a confirm between steps) keeps the phase line. Each is ONE line in the
-- 508px hint box (spec/s193_waiting_panel_spec.lua measures them). Module
-- fields, not locals: the build's shared top-level local budget.
UI_Engine.DEPLOY_HINTS = {
    staging = "Drag unit cards onto your zone, then click Done Staging",
    placing = "Drop each standee into your zone arc, then Confirm Placement",
    equipping = "Drop items from your hand onto your units, then click Done Equipping",
}
UI_Engine.DEPLOY_DECISION_STEP = {
    deploy_select = "staging",
    deploy_place = "placing",
    deploy_equip_select = "equipping",
    deploy_equip_target = "equipping",
    deploy_swap_source = "equipping",
    deploy_swap_target = "equipping",
}

---Hint line for a phase. Every phase but `setup` and `deploy` is a constant
---string.
---@param phase string|nil
---@return string
local function _phase_hint(phase)
    if phase == "setup" then
        return _setup_hint()
    end
    if phase == "deploy" then
        local pd = State.pending_decision
        local step = pd and UI_Engine.DEPLOY_DECISION_STEP[pd.type]
        if step then
            return UI_Engine.DEPLOY_HINTS[step]
        end
    end
    return HINT_TEXTS[phase] or ""
end

-- ============================================================
-- S92 (RP-10, ruling M5-ctl-1): the attention notice in the hint line.
--
-- There is no notice slot in the HUD, and adding one is an XML change; the hint
-- line is the one line every seat already reads. So for
-- `UI_Engine.ATTENTION_HINT_SECONDS` after `State.note_attention` the hint
-- shows "Table check: <card> — <what State believes>" (or "Engine check:" for
-- a decision give-up), and UI_Engine.update keeps showing it while it is live
-- instead of overwriting it with the phase hint. Then it clears and the phase
-- hint is repainted. The chat line stays the record; this is the nudge.
--
-- WHY THE TEXT LIVES ON State (`State._attention_hint`), NOT HERE: State.init
-- must clear it with the rest of the signal, and it must never ride into a
-- save -- State.serialize's whitelist already guarantees the second.
-- The clear is TOKENED by the attention's count, so an older attention's timer
-- can never wipe a newer one's text, and epoch-gated so a timer from the
-- previous game cannot touch the next one.
-- ============================================================
UI_Engine.ATTENTION_HINT_SECONDS = 10
-- S92 fix round: THE HINT BOX IS ONE LINE. engineHintText's content box is
-- 508px at fontSize 13 and line two clips (the XML comment above it). At the
-- Arial metrics ui_spec measures with, 64 glyphs of this house text is ~420px,
-- which leaves room for a capital-heavy card name; the cap is pinned by
-- ui_spec's "the attention hint fits the hint panel". The card name is trimmed
-- first (to between ATTENTION_CARD_MIN and _MAX, giving `believed` the room),
-- then `believed` fills what is left.
UI_Engine.ATTENTION_HINT_MAX = 64
UI_Engine.ATTENTION_CARD_MAX = 26
UI_Engine.ATTENTION_CARD_MIN = 12

---Split a string into characters, UTF-8 safe in busted (bytes) AND in
---MoonSharp (whose string.byte answers one UTF-16 unit per index, codes above
---255 included). A lead byte only claims continuation bytes that really are
---0x80-0xBF, so a lone Latin-1 code from MoonSharp is never merged with its
---neighbour.
---@param s string
---@return string[]
function UI_Engine._glyphs(s)
    local out = {}
    local i, n = 1, #s
    while i <= n do
        local b = s:byte(i)
        local len = 1
        if b and b < 256 then
            if b >= 0xF0 and b <= 0xF7 then
                len = 4
            elseif b >= 0xE0 then
                len = 3
            elseif b >= 0xC0 then
                len = 2
            end
        end
        for k = 1, len - 1 do
            local c = s:byte(i + k)
            if not c or c < 0x80 or c > 0xBF then
                len = 1
                break
            end
        end
        table.insert(out, s:sub(i, i + len - 1))
        i = i + len
    end
    return out
end

---`s` cut to at most `max` characters at a character boundary, "..." marking
---a cut.
---@param s string
---@param max integer
---@return string
function UI_Engine._fit(s, max)
    local g = UI_Engine._glyphs(s)
    if #g <= max then
        return s
    end
    if max <= 3 then
        return table.concat(g, "", 1, math.max(0, max))
    end
    return table.concat(g, "", 1, max - 3) .. "..."
end

---The hint-line text for one attention info: at most ATTENTION_HINT_MAX
---characters, the card trimmed first and `believed` always kept (trimmed).
---@param info table State._attention_last shape
---@return string
function UI_Engine.attention_hint_text(info)
    info = type(info) == "table" and info or {}
    local head = (info.class == "gave_up") and "Engine check: " or "Table check: "
    local sep = " — "
    local believed = (info.believed and info.believed ~= "") and tostring(info.believed) or nil
    -- The card gets what `believed` leaves, between ATTENTION_CARD_MIN and
    -- ATTENTION_CARD_MAX characters; `believed` then fills the rest.
    local card_room = UI_Engine.ATTENTION_CARD_MAX
    if believed then
        local spare = UI_Engine.ATTENTION_HINT_MAX - #UI_Engine._glyphs(head .. sep .. believed)
        card_room = math.max(UI_Engine.ATTENTION_CARD_MIN, math.min(card_room, spare))
    end
    local text = head .. UI_Engine._fit(tostring(info.card or info.source or "the table"), card_room)
    if believed then
        local used = #UI_Engine._glyphs(text .. sep)
        text = text .. sep .. UI_Engine._fit(believed, UI_Engine.ATTENTION_HINT_MAX - used)
    end
    return UI_Engine._fit(text, UI_Engine.ATTENTION_HINT_MAX)
end

---What the hint line should say right now: a live attention, else the phase
---hint.
---@return string
function UI_Engine.hint_text()
    -- S97: while a player holds the unit they are moving, the line is the live
    -- move preview's verdict (Bridge.move_preview_*). It outranks a live
    -- attention: the player is mid-gesture, and the attention comes back on the
    -- drop (the preview's stop repaints through this function).
    local preview = Bridge and Bridge.move_preview_hint and Bridge.move_preview_hint()
    if type(preview) == "string" then
        return preview
    end
    local live = State and State._attention_hint
    if type(live) == "table" and type(live.text) == "string" then
        return live.text
    end
    return _phase_hint(State and State.current_phase)
end

---Show an attention in the hint line for ATTENTION_HINT_SECONDS. Called by
---State.note_attention (pcall'd there); never throws on its own either.
---@param info table
function UI_Engine.show_attention(info)
    -- S92 fix round: no UI to paint, or no Wait to clear it with -> leave no
    -- `_attention_hint` behind (it would hold the hint line forever).
    if not State or not (UI and UI.setAttribute) or not (Wait and Wait.time) then
        return
    end
    local count = type(info) == "table" and info.count or nil
    State._attention_hint = { text = UI_Engine.attention_hint_text(info), count = count }
    -- S97 (review MINOR 3): painted through hint_text(), so a live move
    -- preview keeps the line (its documented priority); the attention shows
    -- as soon as the preview stops, for whatever is left of its window.
    pcall(UI.setAttribute, "engineHintText", "text", UI_Engine.hint_text())
    local same_game = State.epoch_gate and State.epoch_gate() or function()
        return true
    end
    Wait.time(function()
        if not same_game() then
            return
        end
        local live = State._attention_hint
        if type(live) ~= "table" or live.count ~= count then
            return
        end
        State._attention_hint = nil
        pcall(UI.setAttribute, "engineHintText", "text", UI_Engine.hint_text())
    end, UI_Engine.ATTENTION_HINT_SECONDS)
end

-- ============================================================
-- Public API
-- ============================================================

---Return the engine HUD panel XML string.
---@return string
function UI_Engine.get_xml()
    -- The document is built to be installed (main.lua's onLoad setXml), and an
    -- installed document puts the left column back in its declared layout.
    UI_Engine.reset_side_rows()
    return ENGINE_XML
end

--- Whether the installed document's Tooltip text row carries the id "tooltipTextRow" (set by onLoad, main.lua,
--- which installs the document).
UI_Engine._tooltip_row_named = nil

---Give the text row of the mod's Tooltip window the id "tooltipTextRow" (S253). The mod's row has none, and a
---row's height cannot be set without one; the Deck Importer's instructions need a taller row
---(Setup.show_importer_help). The row is the last `<Row preferredHeight="120"` before the window's scroll view,
---with no other row between. Anything else is returned unchanged.
---@param xml string
---@return string xml
---@return boolean named the row carries the id (now or already)
function UI_Engine.name_tooltip_row(xml)
    if type(xml) ~= "string" then
        return xml, false
    end
    -- the scroll view is the mod's element: its id is spelled in two pieces so that the render fence (s37) does
    -- not read this search string as a declaration of ours
    local scroll = xml:find('id="' .. "tooltipTextScroll" .. '"', 1, true)
    if not scroll then
        return xml, false
    end
    local head = xml:sub(1, scroll)
    local row, at
    at = 0
    repeat
        row = at
        at = head:find("<Row", at + 1, true)
    until not at
    if row == 0 then
        return xml, false
    end
    local named = '<Row id="tooltipTextRow" preferredHeight="120"'
    if head:sub(row, row + #named - 1) == named then
        return xml, true
    end
    local plain = '<Row preferredHeight="120"'
    if head:sub(row, row + #plain - 1) ~= plain then
        return xml, false
    end
    return xml:sub(1, row - 1) .. named .. xml:sub(row + #plain), true
end

---Initialize engine HUD by appending XML to existing UI.
function UI_Engine.init()
    UI_Engine.reset_side_rows()
    local existing = UI.getXml() or ""
    UI.setXml(existing .. ENGINE_XML)
end

---Show the engine HUD panel.
function UI_Engine.show()
    -- S95 B2: after a hand-over to manual play the HUD stays down until the
    -- engine is switched on again (EngineMode.set_enabled(true) clears the
    -- flag). Wait has no cancel, so a deferred engine tail scheduled before the
    -- hand-over can still reach this.
    if UI_Engine.engine_layer_off() then
        return
    end
    UI.setAttribute("engineHud", "active", "true")
end

---S95 B2: true after a hand-over to manual play while the switch is off.
---@return boolean
function UI_Engine.engine_layer_off()
    local mode = rawget(_G, "EngineMode")
    return type(mode) == "table" and mode.handed_over == true and mode.enabled ~= true
end

---Hide the engine HUD panel.
function UI_Engine.hide()
    UI.setAttribute("engineHud", "active", "false")
end

---The reaction-prompt button's label, showing BOTH seats.
---
---Both, not just the clicker's, because the setting changes what the OPPONENT
---sees: a player whose reactions never seem to be asked for has no other way to
---find out that the other seat switched their own prompts off, and would report
---it as an engine defect. ASCII only -- this string goes into a `UI.setXml`
---document.
---@return string
function UI_Engine.reaction_toggle_label()
    local function word(pk)
        return State.swift_prompts_on(pk) and "ON" or "OFF"
    end
    return "Reactions  P1:" .. word("player1") .. "  P2:" .. word("player2")
end

---Flip one seat's reaction-prompt setting and repaint the button.
---
---The engine-level entry point, separate from the click handler on purpose: a
---driver, a spec and Stage 3's bot all need to set this without synthesising a
---TTS Player object, and the click handler's only extra job is deciding WHICH
---seat a colour belongs to.
---@param player_key string
---@return boolean now the seat's new setting
function UI_Engine.toggle_swift_prompts(player_key)
    local player = State.players and State.players[player_key]
    if not player then
        return true
    end
    player.swift_prompts = not State.swift_prompts_on(player_key)
    UI.setAttribute("engineReactionToggleBtn", "text", UI_Engine.reaction_toggle_label())
    return player.swift_prompts
end

---S81 (BOT-b): show or hide the "Clash vs Bot" button. Every site that shows
---or hides the mod's `mainMenu` calls this beside it, so the two cannot drift.
---@param active boolean
function UI_Engine.set_vs_bot_menu(active)
    -- 2026-12-11: the landing menu takes this panel's place and covers the mod's
    -- mainMenu; the old vs-bot panel stays declared and hidden.
    UI.setAttribute("engineVsBotMenu", "active", "false")
    UI.setAttribute("engineLanding", "active", active and "true" or "false")
    UI_Engine.landing_open = active and true or false
    -- S353: the Deck Analyser is a screen of the open menu: any menu change (a game starts, the menu comes back)
    -- takes it down, without touching the landing menu set here
    local analyser = rawget(_G, "AnalyserUI")
    if analyser and analyser.close and analyser.is_open then
        pcall(analyser.close, true)
    end
    if active then
        UI_Engine.landing_page("home")
    end
    UI_Engine.menu_music_sync()
end

-- The menu music: the theme of the trailers (made with ElevenLabs), a quieter copy on the owner's Steam Cloud.
-- TTS has one music player for the whole table and no volume call, so the file itself is quiet and the switch
-- is for everyone. It plays while the landing menu is open and pauses when a game starts.
-- The file is OGG: the MP3 copy froze the game for good when it reached its end (measured live three times,
-- from the Steam Cloud and from disk; a 15 s cut of it did not, and the OGG plays through and loops).
UI_Engine.MENU_MUSIC_URL =
    "https://steamusercontent-a.akamaihd.net/ugc/17656347793283324656/238C650A5C2F4FD3233EFA034B9E6CABDDABBAE8/"
UI_Engine.menu_music_on = true
UI_Engine.MENU_MUSIC_LOAD_DELAY_S = 2
UI_Engine.landing_open = true -- the XML declares the landing menu open
UI_Engine._menu_music_playing = false

---Play or pause the menu music to match: the landing menu open and the switch on.
---@return boolean playing
function UI_Engine.menu_music_sync()
    local want = UI_Engine.landing_open == true and UI_Engine.menu_music_on == true
    local mp = rawget(_G, "MusicPlayer")
    if mp ~= nil and want ~= UI_Engine._menu_music_playing then
        local ok = pcall(function()
            if want then
                mp.setCurrentAudioclip({ url = UI_Engine.MENU_MUSIC_URL, title = "Malediction: menu theme" })
                mp.repeat_track = true
                mp.play()
            else
                mp.pause()
                mp.repeat_track = false -- the Tutorial's voice clips play once
            end
        end)
        if ok then
            UI_Engine._menu_music_playing = want
        end
    end
    return UI_Engine._menu_music_playing
end

_G.onLandingMusic = function(_player)
    UI_Engine.menu_music_on = not UI_Engine.menu_music_on
    UI_Engine.menu_set_attr("engineLandingMusicBtn", "text", UI_Engine.menu_music_on and "Music: on" or "Music: off")
    UI_Engine.menu_music_sync()
end

---The landing menu's page: "home" (the three ways to play) or "bots" (the levels).
---@param page string
function UI_Engine.landing_page(page)
    -- (S420) any page change takes the Deck Workshop question down
    UI_Engine.show_workshop_ask(false)
    local bots = page == "bots"
    local learn = page == "learn" -- S244
    local home = not (bots or learn)
    UI_Engine.menu_set_attr("engineLandingHome", "active", home and "true" or "false")
    UI_Engine.menu_set_attr("engineLandingBots", "active", bots and "true" or "false")
    UI_Engine.menu_set_attr("engineLandingLearnPage", "active", learn and "true" or "false")
    local sub = "Rules Engine (fanmade): choose how to play"
    if bots then
        sub = "Play vs Bot: choose your opponent"
    elseif learn then
        sub = "Learn to play: start with the lessons"
    end
    UI_Engine.menu_set_attr("engineLandingSub", "text", sub)
end

---Call a global start handler by name (the mod's or the engine's), as its own button would.
local function landing_start(name, player, a, b)
    local fn = rawget(_G, name)
    if type(fn) == "function" then
        fn(player, a, b)
    end
end

_G.onLandingHome = function(_player)
    UI_Engine.landing_page("home")
end

_G.onLandingBots = function(_player)
    UI_Engine.landing_page("bots")
end

-- S244: Learn to Play opens its own page: Lessons (start here) and the
-- guided first game (the S99 Tutorial, unchanged).
_G.onLandingLearn = function(_player)
    UI_Engine.landing_page("learn")
end

_G.onLandingLessons = function(player)
    landing_start("setupLessons", player)
end

_G.onLandingGuided = function(player)
    landing_start("setupTutorial", player)
end

---S353, the Deck Analyser card: the connector pairing first (AgentLink purpose "analysis"), then the analyser
---(lua/analyser_ui.lua); already paired this session, the analyser at once. No colour gate, as every menu card.
-- The Deck Workshop card has no full-card picture, so it is dark like the menu and glows (gold frame, warm
-- ground) only under the pointer.
_G.onLandingAnalyserEnter = function()
    UI.setAttribute("engineLandingAnalyserBg", "color", "#2A2416F2")
    UI.setAttribute("engineLandingAnalyserBg", "outline", "#F0C85A")
end

_G.onLandingAnalyserExit = function()
    UI.setAttribute("engineLandingAnalyserBg", "color", "#141012F2")
    UI.setAttribute("engineLandingAnalyserBg", "outline", "#F0C85A00")
end

---S420 (owner, 2026-12-30): the Deck Workshop card's question while no agent is paired, shown or taken down.
---@param on boolean
function UI_Engine.show_workshop_ask(on)
    UI_Engine.menu_set_attr("engineLandingWorkshopAsk", "active", on and "true" or "false")
end

---S420: the question's two buttons (AnalyserUI.pair_from_menu: today's pairing; AnalyserUI.continue_without: the
---Workshop unpaired), and a click beside its card (closes it).
_G.onLandingWorkshopPair = function(player)
    local analyser = rawget(_G, "AnalyserUI")
    local color = nil
    pcall(function()
        color = player and player.color
    end)
    if analyser and analyser.pair_from_menu then
        analyser.pair_from_menu(color)
    end
end

_G.onLandingWorkshopWithout = function(player)
    local analyser = rawget(_G, "AnalyserUI")
    local color = nil
    pcall(function()
        color = player and player.color
    end)
    if analyser and analyser.continue_without then
        analyser.continue_without(color)
    end
end

_G.onLandingWorkshopAskClose = function(_player)
    UI_Engine.show_workshop_ask(false)
end

_G.onLandingAnalyser = function(player)
    local analyser = rawget(_G, "AnalyserUI")
    if analyser and analyser.start then
        local color = nil
        pcall(function()
            color = player and player.color
        end)
        analyser.start(color)
    end
end

---Play vs Friend: the mod's own "Clash (Standard Duel)" start, which the engine runs.
_G.onLandingFriend = function(player)
    landing_start("setupVeteran", player, "", "startPrecon")
end

-- S95 (release, Stage B): the "Rules engine" switch on the engineVsBotMenu
-- panel. Module fields, not locals (the build's shared top-level local budget).
UI_Engine.ENGINE_SWITCH_TEXT = {
    on = "Rules engine: ON",
    off = "Rules engine: OFF",
}

-- Panel geometry. Top edge = offset + height / 2 = -179 in both states, just
-- under the mod's mainMenu (see the S81 / S87 / S95 comment on the XML).
UI_Engine.ENGINE_SWITCH_LAYOUT = {
    on = { height = 214, offset = -286, textColor = "Black", colors = "#C9A23A|#E0BA52|#A8862C|#C9A23A88" },
    off = { height = 48, offset = -203, textColor = "#C8C0B8", colors = "#4A4446|#5E5759|#3A3537|#4A444688" },
}

---One guarded attribute write: safe before the XML is installed (and in a spec
---with no UI at all), so the switch can be painted from onLoad at any moment.
---@param id string
---@param attr string
---@param value string
function UI_Engine.menu_set_attr(id, attr, value)
    local ui = rawget(_G, "UI")
    if ui == nil or ui.setAttribute == nil then
        return
    end
    pcall(ui.setAttribute, id, attr, value)
end

---S95: paint the Rules engine switch and show or hide the vs-bot block under it.
---Only `true` reads as ON. Safe to call before the panel exists, and repeatedly.
---`EngineMode.refresh_ui` calls this with `EngineMode.enabled`.
---@param enabled boolean
function UI_Engine.set_engine_switch(enabled)
    -- Every load paints the switch: the moment to start the menu music when the landing menu is up. Two seconds
    -- later, so a save loaded in the middle of a game has closed the menu first and no music starts in a game.
    local wait = rawget(_G, "Wait")
    if wait ~= nil and UI_Engine.landing_open == true and not UI_Engine._menu_music_playing then
        pcall(function()
            wait.time(UI_Engine.menu_music_sync, UI_Engine.MENU_MUSIC_LOAD_DELAY_S)
        end)
    end
    local key = (enabled == true) and "on" or "off"
    local layout = UI_Engine.ENGINE_SWITCH_LAYOUT[key]
    UI_Engine.menu_set_attr("engineSwitchBtn", "text", UI_Engine.ENGINE_SWITCH_TEXT[key])
    UI_Engine.menu_set_attr("engineSwitchBtn", "colors", layout.colors)
    UI_Engine.menu_set_attr("engineVsBotBlock", "active", key == "on" and "true" or "false")
    UI_Engine.menu_set_attr("engineVsBotMenu", "height", tostring(layout.height))
    UI_Engine.menu_set_attr("engineVsBotMenu", "offsetXY", "0 " .. tostring(layout.offset))
    -- LAST (measured live, 2026-12-03): written before `colors`, the text colour
    -- of an ON -> OFF switch stayed black on the dark button; written last it
    -- takes.
    UI_Engine.menu_set_attr("engineSwitchBtn", "textColor", layout.textColor)
end

---S95: true once a game is under way, so the switch must not move. The same
---test main.lua's onLoad uses for "a game in progress" (the Bot.after_load
---call): past the setup phase, or setup committed (Setup.commit_start_game sets
---State.setup_started). Engine state only: a hand-played game with the engine
---OFF never leaves State's setup phase, so this cannot see one.
---@return boolean
function UI_Engine.engine_game_in_progress()
    if type(State) ~= "table" then
        return false
    end
    return (State.current_phase ~= nil and State.current_phase ~= "setup") or State.setup_started == true
end

-- Written into engineAboutText when the panel opens. Plain ASCII.
UI_Engine.ABOUT_TEXT = table.concat({
    "The rules engine is an optional, automated way to play Clash (Standard Duel), the 1v1 mode. "
        .. "It is built on the official Malediction mod and uses its cards, standees and table.",
    "What it does for you: it runs the turn and phase flow and tracks AP. It shows movement ranges "
        .. "and paths, and checks line of effect and engagement. It rolls the real dice for attacks, "
        .. "applies damage, and offers reactions and swift spells when they can be played. It handles "
        .. "terrain, husks and relics, tracks mastery and checks for the win. Each choice you need to "
        .. "make appears as a prompt on the HUD.",
    "How to play: hot seat at one computer, or online with two players in the Red and Blue seats.",
    "Learning against bots: Easy and Normal start a game against a bot; Hard pairs Claude, "
        .. "which plays Blue through the connector. You play Red.",
    "Turning it off: switch the rules engine off here at the main menu. With it off, the official "
        .. "mod plays as it always has, with nothing changed. In a game between two players you can also "
        .. "switch to manual play mid-game (the Switch to manual play button by the HUD): the table stays "
        .. "as it is and you "
        .. "carry on with the official tools. This cannot be undone for that game.",
    "Other modes (Allegiance, Nemesis, Dominion, Precon and Intro) always play by hand.",
}, "\n\n")

---S95: engineSwitchBtn. Flip the rules engine on or off from the main menu.
---Refuses while a game is in progress: the switch decides which rules run a
---game, so it belongs to the menu only. Defined through _G because the name is
---looked up by XmlUI and is not in .luacheckrc's globals list.
---@param _player table|nil the clicking Player (unused: any seat may flip it)
_G.onEngineSwitchToggle = function(_player)
    if UI_Engine.engine_game_in_progress() then
        printToAll(
            "[Engine] The rules engine can only be switched at the main menu, before a game starts.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        return
    end
    local mode = rawget(_G, "EngineMode")
    if type(mode) ~= "table" or type(mode.set_enabled) ~= "function" then
        printToAll("[Engine] The rules engine switch is not available in this build.", { r = 1, g = 0.7, b = 0.4 })
        return
    end
    mode.set_enabled(not mode.enabled)
    local on = mode.enabled == true
    -- S-D fix round (M3): the switch cancels an agent start still pairing
    -- (the pairing panel is not modal).
    local link = rawget(_G, "AgentLink")
    if type(link) == "table" and type(link.cancel_pending_start) == "function" then
        pcall(link.cancel_pending_start)
    end
    -- set_enabled repaints through EngineMode.refresh_ui; painting again here is
    -- harmless (set_engine_switch is idempotent) and keeps the button honest if
    -- refresh_ui is ever left unwired.
    UI_Engine.set_engine_switch(on)
    if on then
        printToAll(
            "[Engine] Rules engine ON: Clash (Standard Duel) and the vs-Bot buttons now run on the automated engine.",
            { r = 0.9, g = 0.8, b = 0.4 }
        )
    else
        printToAll("[Engine] Rules engine OFF: the official mod plays as usual.", { r = 0.8, g = 0.8, b = 0.8 })
    end
end

---S95: engineAboutBtn. Show the About the engine panel.
---@param _player table|nil
_G.onEngineAboutOpen = function(_player)
    UI_Engine.menu_set_attr("engineAboutText", "text", UI_Engine.ABOUT_TEXT)
    UI_Engine.menu_set_attr("engineAboutPanel", "active", "true")
end

---S95: engineAboutCloseBtn. Hide the About the engine panel.
---@param _player table|nil
_G.onEngineAboutClose = function(_player)
    UI_Engine.menu_set_attr("engineAboutPanel", "active", "false")
end

-- ============================================================
-- S95 B2 (ruling R-9): "Switch to manual play"
-- ============================================================

---True when the manual-play button should show: a two-human engine game is
---in progress, past setup. One predicate with the refusal
---(`EngineMode.handover_refusal`): shown exactly when the hand-over would go
---ahead. Hidden when the module is absent.
---@return boolean
function UI_Engine.manual_play_available()
    local mode = rawget(_G, "EngineMode")
    if type(mode) ~= "table" or type(mode.handover_refusal) ~= "function" then
        return false
    end
    return mode.handover_refusal() == nil
end

---S95 review F10: the chat line a click from outside the two seats gets.
UI_Engine.MANUAL_SEAT_REFUSAL = "[Engine] Only the Red and Blue players can switch the game to manual play."

---S95 review F9: State._game_epoch when the confirm opened (nil = closed).
UI_Engine._manual_confirm_epoch = nil

---The chat line a confirm left over from an earlier game gets.
UI_Engine.MANUAL_STALE_CONFIRM = "[Engine] That confirm belonged to an earlier game, so nothing was switched."

---True when the clicker may switch the game to manual: a player seated at
---one of the two seat colours (`State.players[pk].color`). A scripted call
---(no Player, or a colour that cannot be read) is the session owner's driver
---and is allowed, as the bot toggle allows it.
---@param player table|nil
---@return boolean
function UI_Engine.manual_click_allowed(player)
    local colour = nil
    pcall(function()
        colour = player and player.color
    end)
    if colour == nil then
        return true
    end
    local p = State and State.players or {}
    local red = (p.player1 and p.player1.color) or "Red"
    local blue = (p.player2 and p.player2.color) or "Blue"
    return colour == red or colour == blue
end

---The HUD's left column, top to bottom (panel ids; each button is id .. "Btn").
UI_Engine.SIDE_ROW_IDS = { "engineReactionToggle", "engineBotToggle", "engineCuesToggle", "engineManualToggle" }

---Row sizes. The rows that are shown stack from y 0 with no empty slot:
---`full` for one to three of them, `compact` for all four, which ends at
---y -117, clear of the prompt bar at y -146 (spec/s262_cues_spec.lua).
UI_Engine.SIDE_ROW_LAYOUT = {
    full = { height = 36, padding = 4, font = 13, pitch = 40 },
    compact = { height = 27, padding = 3, font = 12, pitch = 30 },
}

---Which rows are shown, in SIDE_ROW_IDS order. Reactions and Cues are never
---hidden on their own (only with the whole HUD); Bot follows
---UI_Engine.bot_toggle_visible, Manual UI_Engine.manual_play_available.
---@return boolean[]
function UI_Engine.side_rows_visible()
    return { true, UI_Engine.bot_toggle_visible() == true, true, UI_Engine.manual_play_available() == true }
end

---The visibility set last laid out ("1101" style, SIDE_ROW_IDS order), nil =
---lay out on the next paint. nil at every script load; reset by
---UI_Engine.get_xml / UI_Engine.init, because an installed document is back in
---its declared layout (Bot shown, Manual hidden: three full rows).
UI_Engine._side_rows_painted = nil

---Forget the painted layout, so the next paint writes it all again.
function UI_Engine.reset_side_rows()
    UI_Engine._side_rows_painted = nil
end

---Move and size the shown rows for the visibility set `vis`. Hidden rows are
---not written (they take no slot; a row is laid out again when it shows,
---because the set then differs). Writes nothing while the set is the one last
---laid out. A layout written while the document is still being applied
---(`UI.loading`) is not remembered: the document's declared state may land
---over it, so the next paint repeats it.
---@param vis boolean[]
function UI_Engine.paint_side_rows(vis)
    local key, count = "", 0
    for i = 1, #UI_Engine.SIDE_ROW_IDS do
        key = key .. (vis[i] and "1" or "0")
        count = count + (vis[i] and 1 or 0)
    end
    if UI_Engine._side_rows_painted == key then
        return
    end
    local size = count >= #UI_Engine.SIDE_ROW_IDS and UI_Engine.SIDE_ROW_LAYOUT.compact
        or UI_Engine.SIDE_ROW_LAYOUT.full
    local slot = 0
    for i, id in ipairs(UI_Engine.SIDE_ROW_IDS) do
        if vis[i] then
            UI_Engine.menu_set_attr(id, "offsetXY", "-198 " .. tostring(-slot * size.pitch))
            UI_Engine.menu_set_attr(id, "height", tostring(size.height))
            UI_Engine.menu_set_attr(id, "padding", tostring(size.padding))
            UI_Engine.menu_set_attr(id .. "Btn", "fontSize", tostring(size.font))
            slot = slot + 1
        end
    end
    local loading = false
    local ui = rawget(_G, "UI")
    pcall(function()
        loading = ui ~= nil and ui.loading == true
    end)
    UI_Engine._side_rows_painted = (not loading) and key or nil
end

---Paint the left column from its predicates: rows that hide go first, then
---the shown rows move, then rows that show appear (so no row is seen in a
---stale place). Bot's and Manual's `active` are written on every call (a
---projection of State, never read back); the layout only when the set changed.
---The one entry point for every row visibility change.
function UI_Engine.paint_side_column()
    local vis = UI_Engine.side_rows_visible()
    local toggled = { { 2, "engineBotToggle" }, { 4, "engineManualToggle" } }
    for _, t in ipairs(toggled) do
        if not vis[t[1]] then
            UI_Engine.menu_set_attr(t[2], "active", "false")
        end
    end
    UI_Engine.paint_side_rows(vis)
    for _, t in ipairs(toggled) do
        if vis[t[1]] then
            UI_Engine.menu_set_attr(t[2], "active", "true")
        end
    end
end

---Show or hide the manual-play button from the predicate (the whole column).
function UI_Engine.paint_manual_toggle()
    UI_Engine.paint_side_column()
end

---The confirm's question, naming the round play continues from.
---@param round any
---@return string
function UI_Engine.manual_confirm_text(round)
    return "Switch this game to manual play? The rules engine turns off and you continue by hand from round "
        .. tostring(tonumber(round) or 1)
        .. ". This cannot be undone."
end

---engineManualToggleBtn: open the confirm, or refuse with one chat line and
---show nothing. Either seated player may press it (R-10): the hand-over is a
---table decision, and the confirm names what it does. A spectator gets one
---chat line (F10).
---@param player table|nil
_G.onManualPlayClick = function(player)
    if player and Lesson and Lesson.on and Lesson.refuse("hud_toggle", { id = "manual" }) then
        return -- S244
    end
    if not UI_Engine.manual_click_allowed(player) then
        printToAll(UI_Engine.MANUAL_SEAT_REFUSAL, { r = 1, g = 0.7, b = 0.4 })
        return
    end
    local mode = rawget(_G, "EngineMode")
    if type(mode) ~= "table" or type(mode.handover_refusal) ~= "function" then
        printToAll("[Engine] Manual play is not available in this build.", { r = 1, g = 0.7, b = 0.4 })
        return
    end
    local why = mode.handover_refusal()
    if why then
        mode.say_refusal(why)
        -- Review R-D6: close_manual_vote, not just active="false" -- a vote
        -- left set here kept its window, and the timeout later printed a line
        -- about a panel that was already gone.
        UI_Engine._manual_confirm_epoch = nil
        UI_Engine.close_manual_vote()
        UI_Engine.paint_manual_toggle()
        return
    end
    -- Review R-H5: a press while a vote is open keeps that vote (its votes and
    -- its window); restarting it wiped the other seat's acceptance.
    if
        State.hot_seat == false
        and UI_Engine._manual_votes ~= nil
        and UI_Engine._manual_confirm_epoch ~= nil
        and UI_Engine._manual_confirm_epoch == State._game_epoch
    then
        return
    end
    UI_Engine._manual_confirm_epoch = State._game_epoch
    if State.hot_seat == false then
        UI_Engine.open_manual_vote(player)
        return
    end
    -- Hot seat (unchanged): one human, one confirm. "" clears a restriction
    -- an online vote may have left on the panel.
    UI_Engine._manual_votes = nil
    UI_Engine._manual_hot_confirm_open = true
    UI_Engine.menu_set_attr("engineManualConfirmText", "text", UI_Engine.manual_confirm_text(State.round))
    UI_Engine.menu_set_attr("engineManualConfirm", "visibility", "")
    UI_Engine.menu_set_attr("engineManualConfirm", "active", "true")
end

-- ============================================================
-- S193 (6.9b, owner ruling 2026-12-05): online, BOTH players accept.
--
-- Online the hand-over is a table decision two people make. Pressing the
-- button opens the confirm for both seats (visibility "Red|Blue"); each seat's
-- "Switch to manual" is a vote, and the switch happens only once every seated
-- seat has voted. Either seat's "Keep the engine", or MANUAL_VOTE_SECONDS with
-- no full vote, cancels, with one line to both. Pressing the button is not a
-- vote: the presser accepts on the confirm like the other seat (the same two
-- steps as hot seat). A seat whose colour is unseated is not waited for (the
-- fall-open rule), and a scripted Yes (no Player) hands over at once, as today.
-- ============================================================

---Seconds the online vote stays open.
UI_Engine.MANUAL_VOTE_SECONDS = 60

---nil, or { player1 = true?, player2 = true? }: who has accepted so far.
UI_Engine._manual_votes = nil

---Review R-S4: true while a HOT-SEAT confirm (one Yes hands over) is open.
---If the table goes online under it, it becomes a vote (UI_Engine.
---manual_went_online, and onManualPlayConfirm's own check at click time).
UI_Engine._manual_hot_confirm_open = false

---Review R-S4: the table just went online. A hot-seat confirm still open is
---reopened as a vote for both seats, so a single Yes cannot hand the game over.
function UI_Engine.manual_went_online()
    if UI_Engine._manual_hot_confirm_open and UI_Engine._manual_votes == nil then
        UI_Engine.open_manual_vote(nil)
    end
end

---Bumped on every open and close, so an old timeout cannot close a newer vote.
UI_Engine._manual_vote_token = 0

---The seat colour of a player_key, or nil.
---@param pk string
---@return string|nil
function UI_Engine._seat_colour(pk)
    local p = State.players and State.players[pk]
    return p and p.color or nil
end

---The seat (player_key) a click came from, or nil (scripted, or a spectator).
---@param player table|nil
---@return string|nil
function UI_Engine._clicker_seat(player)
    local colour = nil
    pcall(function()
        colour = player and player.color
    end)
    if colour == nil then
        return nil
    end
    for _, pk in ipairs({ "player1", "player2" }) do
        if UI_Engine._seat_colour(pk) == colour then
            return pk
        end
    end
    return nil
end

---The seats the vote waits for: every seat whose colour is seated.
---@return string[]
function UI_Engine._manual_voters()
    local out = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        local colour = UI_Engine._seat_colour(pk)
        local seated = colour and Bridge and Bridge._color_seated and Bridge._color_seated(colour)
        if colour and (seated or not (Bridge and Bridge._color_seated)) then
            table.insert(out, pk)
        end
    end
    return out
end

---The confirm text online: the question, and that both must accept.
---@param round any
---@return string
function UI_Engine.manual_vote_text(round)
    return UI_Engine.manual_confirm_text(round) .. " Both players must accept."
end

---Close an online vote: hide the panel, forget the votes, stop the timeout.
function UI_Engine.close_manual_vote()
    UI_Engine._manual_votes = nil
    UI_Engine._manual_hot_confirm_open = false
    UI_Engine._manual_vote_token = UI_Engine._manual_vote_token + 1
    UI_Engine.menu_set_attr("engineManualConfirm", "active", "false")
    UI_Engine.menu_set_attr("engineManualConfirm", "visibility", "")
end

---Open the confirm for both seats and start the timeout.
---@param player table|nil the presser
function UI_Engine.open_manual_vote(player)
    UI_Engine._manual_votes = {}
    UI_Engine._manual_vote_token = UI_Engine._manual_vote_token + 1
    local token = UI_Engine._manual_vote_token
    local colours = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        local c = UI_Engine._seat_colour(pk)
        if c then
            table.insert(colours, c)
        end
    end
    UI_Engine.menu_set_attr("engineManualConfirmText", "text", UI_Engine.manual_vote_text(State.round))
    UI_Engine.menu_set_attr("engineManualConfirm", "visibility", table.concat(colours, "|"))
    UI_Engine.menu_set_attr("engineManualConfirm", "active", "true")
    local who = UI_Engine._seat_colour(UI_Engine._clicker_seat(player) or "") or "A player"
    printToAll(
        "[Engine] "
            .. who
            .. " asked to switch this game to manual play. Both players must accept within "
            .. tostring(UI_Engine.MANUAL_VOTE_SECONDS)
            .. " seconds.",
        { r = 0.9, g = 0.8, b = 0.4 }
    )
    -- A Wait.condition, not a Wait.time: it ends quietly the moment this vote
    -- closes (decided, cancelled, or replaced by a newer one), and only its
    -- timeout cancels. The token keeps an old window off a newer vote.
    if Wait and Wait.condition then
        Wait.condition(
            function() end,
            function()
                return UI_Engine._manual_votes == nil or UI_Engine._manual_vote_token ~= token
            end,
            UI_Engine.MANUAL_VOTE_SECONDS,
            function()
                if UI_Engine._manual_votes == nil or UI_Engine._manual_vote_token ~= token then
                    return
                end
                UI_Engine._manual_confirm_epoch = nil
                UI_Engine.close_manual_vote()
                printToAll(UI_Engine.MANUAL_VOTE_TIMEOUT, { r = 1, g = 0.7, b = 0.4 })
            end
        )
    end
end

---The line both seats get when the vote times out.
UI_Engine.MANUAL_VOTE_TIMEOUT =
    "[Engine] No switch to manual play: both players did not accept within the time. The engine stays on."

---Hand the game over (the confirmed path, both modes).
function UI_Engine._do_manual_handover()
    UI_Engine.close_manual_vote()
    local mode = rawget(_G, "EngineMode")
    if type(mode) == "table" and type(mode.handover_to_manual) == "function" then
        mode.handover_to_manual()
    end
    UI_Engine.paint_manual_toggle()
end

---engineManualConfirmYes: hand over. The refusals are checked again inside
---(the table may have changed while the confirm was open), and a confirm
---opened in a different game (State._game_epoch moved) refuses (F9).
---S193 (6.9b): online, a seat's Yes is a vote; the hand-over waits for both.
---@param player table|nil
_G.onManualPlayConfirm = function(player)
    if not UI_Engine.manual_click_allowed(player) then
        printToAll(UI_Engine.MANUAL_SEAT_REFUSAL, { r = 1, g = 0.7, b = 0.4 })
        return
    end
    local opened = UI_Engine._manual_confirm_epoch
    if opened == nil or opened ~= State._game_epoch then
        UI_Engine._manual_confirm_epoch = nil
        UI_Engine.close_manual_vote()
        printToAll(UI_Engine.MANUAL_STALE_CONFIRM, { r = 1, g = 0.7, b = 0.4 })
        UI_Engine.paint_manual_toggle()
        return
    end
    local seat = UI_Engine._clicker_seat(player)
    -- Review R-S4: a confirm opened in hot seat (no vote) that a seated player
    -- answers after the table went online is a vote, not a hand-over: reopen
    -- it as one and count this Yes. A scripted Yes (no seat) still hands over.
    if State.hot_seat == false and UI_Engine._manual_votes == nil and seat ~= nil then
        UI_Engine.open_manual_vote(player)
    end
    local votes = UI_Engine._manual_votes
    if votes ~= nil and seat ~= nil then
        votes[seat] = true
        local waiting_for = nil
        for _, pk in ipairs(UI_Engine._manual_voters()) do
            if not votes[pk] then
                waiting_for = pk
                break
            end
        end
        if waiting_for then
            -- The accepter's panel goes; the other seat's stays.
            UI_Engine.menu_set_attr("engineManualConfirm", "visibility", UI_Engine._seat_colour(waiting_for) or "")
            printToAll(
                "[Engine] "
                    .. tostring(UI_Engine._seat_colour(seat))
                    .. " accepts manual play; waiting for "
                    .. tostring(UI_Engine._seat_colour(waiting_for))
                    .. ".",
                { r = 0.9, g = 0.8, b = 0.4 }
            )
            return
        end
    end
    UI_Engine._manual_confirm_epoch = nil
    UI_Engine._do_manual_handover()
end

---engineManualConfirmNo: keep the engine. Closes the confirm, changes nothing.
---S193 (6.9b): online, either seat's No cancels the vote, with a line to both;
---a spectator's click is refused.
---@param player table|nil
_G.onManualPlayCancel = function(player)
    if UI_Engine._manual_votes ~= nil then
        if not UI_Engine.manual_click_allowed(player) then
            printToAll(UI_Engine.MANUAL_SEAT_REFUSAL, { r = 1, g = 0.7, b = 0.4 })
            return
        end
        local who = UI_Engine._seat_colour(UI_Engine._clicker_seat(player) or "") or "A player"
        -- The epoch goes too: a Yes still in flight after this No refuses as
        -- a stale confirm instead of handing over.
        UI_Engine._manual_confirm_epoch = nil
        UI_Engine.close_manual_vote()
        printToAll(
            "[Engine] " .. who .. " kept the rules engine: no switch to manual play.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        return
    end
    UI_Engine._manual_hot_confirm_open = false
    UI_Engine.menu_set_attr("engineManualConfirm", "active", "false")
end

---The seat's bot level word ("Easy" / "Normal" / "Hard"), nil-safe when the
---Bot module is not loaded (a spec that never requires it). A module field,
---not a local: the build shares one top-level local budget (near 200 here).
---@param seat string
---@return string
function UI_Engine.bot_level_word(seat)
    return (Bot and Bot.level_word and Bot.level_word(seat)) or "Normal"
end

---S81 (BOT-f): the Blue-seat toggle's label, from the roster. ASCII only.
---S87: a bot seat names its level, Normal included: "Blue: Bot (Normal)" (level key `hard`).
---@return string
function UI_Engine.bot_toggle_label()
    -- S152 fix round (E5): an agent seat reads "Blue: Agent"; S156 (S-D): with the
    -- link loaded, "Blue: Agent (Hard)" or "Blue: Agent (Hard, not paired)".
    if State.is_remote and State.is_remote("player2") then
        local link = rawget(_G, "AgentLink")
        if type(link) == "table" and type(link.toggle_label) == "function" then
            return link.toggle_label()
        end
        return "Blue: Agent"
    end
    local bot = State.is_bot and State.is_bot("player2")
    return "Blue: " .. (bot and ("Bot (" .. UI_Engine.bot_level_word("player2") .. ")") or "Human")
end

-- S193 (2.3): the prompts whose seat IS the seat whose turn it is -- setup,
-- bids, the deploy-order and first-activator choices, deploying, the action
-- menu, the relic claims. The turn strip ("P1 Turn") follows their
-- player_key. Reaction prompts (a swift window, Andravon's Protection, a
-- damage absorb, a retaliation offer, ...) are deliberately ABSENT: the strip
-- moving to the other seat mid-activation would tell the table that seat was
-- asked something. An allowlist, so a new reaction type is safe by default.
UI_Engine.TURN_OWNER_TYPES = {
    -- 2026-12-23: the agent's planning step (its seat's, like the mulligan)
    agent_plan = true,
    mulligan = true,
    setup_bid = true,
    setup_bid_choice = true,
    setup_bid_tiebreak_roll = true,
    deployment_zone_choice = true,
    initiative_bid_challenger = true,
    initiative_bid_holder = true,
    deploy_order = true,
    action_first_activator = true,
    deploy_select = true,
    deploy_place = true,
    deploy_equip_select = true,
    deploy_equip_target = true,
    deploy_swap_source = true,
    deploy_swap_target = true,
    action_select_unit = true,
    action_choose_action = true,
    end_phase_claim_order = true,
    relic_claim = true,
}

---S193 (2.3): the seat the turn strip names. A turn-owner prompt's seat (the
---roll-off's roller, S99 F5), else the placing seat while placement drops are
---open with nothing pending, else State.active_player. Presentation only:
---nothing is written to State.
---@return string|nil player_key
function UI_Engine.turn_strip_seat()
    local pd = State.pending_decision
    if pd and UI_Engine.TURN_OWNER_TYPES[pd.type] then
        local seat = pd.player_key
        if pd.type == "setup_bid_tiebreak_roll" then
            seat = (pd.context and pd.context.roll_for) or pd.player_key
        end
        if seat == "player1" or seat == "player2" then
            return seat
        end
    elseif pd == nil and Placement and Placement.drops_open and Placement.drops_open() then
        local turn = State.placement and State.placement.turn
        if turn == 1 or turn == 2 then
            return turn == 2 and "player2" or "player1"
        end
    end
    return State.active_player
end

---S193 (6.2): the AP bar, "AP left: X of 2" ("AP: 0/2" read as "0 used").
---@param name string
---@param ap number
---@return string
function UI_Engine.activation_info_text(name, ap)
    return tostring(name) .. "  |  AP left: " .. tostring(ap) .. " of " .. tostring(Config.AP_PER_ACTIVATION)
end

---S193 (6.9): the Blue Human/Bot toggle shows in hot seat, and online only
---while some seat is a bot (or an agent). Two humans online have no bot to
---control, and the button read as a control over the other player.
---@return boolean
---S193 F5: and online while Blue's seat is ABSENT in a locked game
---(Bridge.seat_absent): Red may then hand the empty seat to the bot
---(UI_Engine.red_may_seat_blue_bot).
function UI_Engine.bot_toggle_visible()
    if State.hot_seat ~= false then
        return true
    end
    if UI_Engine.blue_seat_absent() then
        return true
    end
    if Bridge and Bridge.any_bot_seat then
        return (Bridge.any_bot_seat()) == true
    end
    return (State.is_bot and (State.is_bot("player1") or State.is_bot("player2"))) == true
end

---S193 F5: is Blue's seat absent in a locked online game? Never throws; a
---build without Bridge.seat_absent reads false.
---@return boolean
function UI_Engine.blue_seat_absent()
    if not (Bridge and Bridge.seat_absent) then
        return false
    end
    local ok, absent = pcall(Bridge.seat_absent, "player2")
    return ok and absent == true
end

---S193 F5: may `colour` (online, not Blue) flip the Blue seat? Only Red, and
---only while Blue's seat is absent (Blue left a locked online game). Only
---Blue can be a bot (the bot plays Blue), so an empty Red seat continues
---through the manual-play vote instead, which waits only for seated seats.
---@param colour string|nil
---@return boolean
function UI_Engine.red_may_seat_blue_bot(colour)
    local red = (State.players.player1 and State.players.player1.color) or "Red"
    return colour ~= nil and colour == red and UI_Engine.blue_seat_absent()
end

---S193 F5: paint the toggle panel's visibility from the predicate. Called by
---UI_Engine.update and by the seat-map callbacks (a seat emptying shows it).
function UI_Engine.paint_bot_toggle()
    -- The whole column: Bot showing or hiding moves the rows under it.
    UI_Engine.paint_side_column()
end

---S262: one seat's HUD info cell, "P1  Echo: 7  Mastery: 3  [INIT]". `echo` /
---`mastery` may be rich text (lua/cues.lua highlights a figure that counts).
---@param label string "P1" | "P2"
---@param echo number|string
---@param mastery number|string
---@param suffix string|nil "  [INIT]" or ""
---@return string
function UI_Engine.player_info_text(label, echo, mastery, suffix)
    return tostring(label) .. "  Echo: " .. tostring(echo) .. "  Mastery: " .. tostring(mastery) .. (suffix or "")
end

---S262: paint one seat's info cell. Cues.hud_paint takes it while a figure is
---counting to a new value (it painted the cell itself and returns true); every
---other time the plain text is written here, exactly as before.
---@param pk string "player1" | "player2"
---@param label string "P1" | "P2"
---@param p table State.players[pk]
---@param suffix string "  [INIT]" or ""
function UI_Engine.paint_player_info(pk, label, p, suffix)
    local id = (pk == "player1") and "engineP1Info" or "engineP2Info"
    local cues = rawget(_G, "Cues")
    if type(cues) == "table" and type(cues.hud_paint) == "function" then
        local ok, owned = pcall(cues.hud_paint, pk, label, p.echo, p.mastery, suffix)
        if ok and owned == true then
            return
        end
    end
    UI.setAttribute(id, "text", UI_Engine.player_info_text(label, p.echo, p.mastery, suffix))
end

---S262: the table cues button's label ("Cues: ON" when lua/cues.lua is absent).
---@return string
function UI_Engine.cues_toggle_label()
    local cues = rawget(_G, "Cues")
    if type(cues) == "table" and type(cues.toggle_label) == "function" then
        local ok, label = pcall(cues.toggle_label)
        if ok and type(label) == "string" then
            return label
        end
    end
    return "Cues: ON"
end

---S262: engineCuesToggleBtn -- table cues on / off, for the whole table (they
---are drawn on shared objects, so there is no per-seat setting). Repaints its
---own label; the setting rides the save (Cues.save_fields).
---
---Gated as the other HUD toggles are: a Lesson refuses it (Lesson.refuse
---"hud_toggle", as onSwiftPromptsToggle / onBotSeatToggle / the manual play
---button), and only a player seated at Red or Blue may switch it -- a
---spectator is told why and changes nothing (UI_Engine.manual_click_allowed:
---a scripted call with no Player is the session owner's driver and passes).
---@param player any the clicking Player
function onCuesToggle(player)
    if player and Lesson and Lesson.on and Lesson.refuse("hud_toggle", { id = "cues" }) then
        return -- the lesson keeps its own table
    end
    if not UI_Engine.manual_click_allowed(player) then
        local colour = nil
        pcall(function()
            colour = player.color
        end)
        if colour and broadcastToColor then
            pcall(
                broadcastToColor,
                "Table cues: only the Red and Blue players can switch them.",
                colour,
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        return
    end
    local cues = rawget(_G, "Cues")
    if type(cues) ~= "table" or type(cues.set_enabled) ~= "function" then
        return
    end
    pcall(cues.set_enabled, not cues.enabled())
    UI.setAttribute("engineCuesToggleBtn", "text", UI_Engine.cues_toggle_label())
end

---Update all HUD values from current State.
function UI_Engine.update()
    if not State then
        return
    end

    -- Round
    UI.setAttribute("engineRound", "text", "Round: " .. State.round)

    -- Phase
    local phase_text = PHASE_NAMES[State.current_phase] or State.current_phase
    UI.setAttribute("enginePhase", "text", "Phase: " .. phase_text)

    -- Hint: next-step guidance. Setup resolves to a sub-state (C#8); every
    -- other phase is one string. S92 (M5-ctl-1): a live attention takes
    -- precedence -- see UI_Engine.hint_text.
    UI.setAttribute("engineHintText", "text", UI_Engine.hint_text())

    -- Active player. S49: once the game is over the seat badge names the
    -- winner in their colour instead of a turn nobody is taking.
    local result = State.game_result
    if result and (result.winner == "player1" or result.winner == "player2") then
        local win_num = result.winner == "player1" and "1" or "2"
        local win_color = result.winner == "player1" and "#FF6B6B" or "#6BA3FF"
        UI.setAttribute("engineActivePlayer", "text", "P" .. win_num .. " Wins")
        UI.setAttribute("engineActivePlayer", "color", win_color)
    elseif result and result.winner == "draw" then
        -- S153: a both-short tie on mastery. Nobody's colour, nobody's turn.
        UI.setAttribute("engineActivePlayer", "text", "Draw")
        UI.setAttribute("engineActivePlayer", "color", "#FFFFFF")
    else
        -- S99 F5: a d20 roll-off prompt names its own seat (context.roll_for).
        -- State.active_player is not that seat during setup or a bid tie --
        -- live (hot seat) the strip read "P1 Turn" beside "Blue: roll your
        -- d20". Presentation only: nothing is written to State.
        local strip_pk = UI_Engine.turn_strip_seat()
        local active_num = strip_pk == "player1" and "1" or "2"
        local active_color = strip_pk == "player1" and "#FF6B6B" or "#6BA3FF"
        UI.setAttribute("engineActivePlayer", "text", "P" .. active_num .. " Turn")
        UI.setAttribute("engineActivePlayer", "color", active_color)
    end

    -- Player info
    local p1 = State.players.player1
    local p2 = State.players.player2
    -- S51 CA-36: the initiative holder's cell carries "  [INIT]" (ASCII: no
    -- glyph risk in TTS fonts). BOTH cells are rewritten on every update, so a
    -- flip clears the old holder's marker in the same paint. Only once somebody
    -- HOLDS initiative (F1): State.init seeds State.initiative = "player1", and
    -- painting that seed marked P1 through placement, both mulligans and the
    -- setup bid itself -- whose stake IS initiative -- while the token sat
    -- (correctly) on its neutral home.
    local held = State.initiative_assigned == true
    local p1_init = held and State.initiative == "player1" and "  [INIT]" or ""
    local p2_init = held and State.initiative == "player2" and "  [INIT]" or ""
    -- S262: through UI_Engine.paint_player_info, so a real change counts to
    -- its new figure (lua/cues.lua); the text is otherwise the same.
    UI_Engine.paint_player_info("player1", "P1", p1, p1_init)
    UI_Engine.paint_player_info("player2", "P2", p2, p2_init)

    -- S32: the reaction-prompt switch, repainted FROM STATE on every update.
    --
    -- 🔴 NEVER READ BACK FROM THE BUTTON. `UI.setAttribute` is asynchronous, and
    -- `UI.getAttribute` returns the XML-DECLARED value rather than the runtime
    -- one -- so a handler that toggled by reading the current label would flip
    -- between "whatever the XML literal says" and one other value forever.
    -- State is the single source of truth; this line is a projection of it.
    UI.setAttribute("engineReactionToggleBtn", "text", UI_Engine.reaction_toggle_label())
    -- S81 (BOT-f): the same projection-of-State rule for the bot toggle.
    UI.setAttribute("engineBotToggleBtn", "text", UI_Engine.bot_toggle_label())
    -- S193 (6.9): online with no bot seat, the toggle panel hides. S95 B2:
    -- the manual-play button, the same rule again. One paint for both: the
    -- left column is laid out from the rows it shows.
    UI_Engine.paint_side_column()
    -- S262: the table cues switch (its setting lives in lua/cues.lua).
    UI.setAttribute("engineCuesToggleBtn", "text", UI_Engine.cues_toggle_label())

    -- Activation info (AP display)
    if State.current_activation then
        local act = State.current_activation
        local unit = State.units[act.unit_id]
        local name = unit and unit.card_name or act.unit_id
        UI.setAttribute("engineActivationInfo", "text", UI_Engine.activation_info_text(name, act.ap))
        UI.setAttribute("engineActivation", "active", "true")
    else
        UI.setAttribute("engineActivation", "active", "false")
    end
end

-- ============================================================
-- XML onClick callbacks (TTS globals)
-- ============================================================

---engineReactionToggleBtn: flip the CLICKING seat's reaction-prompt setting.
---
---TTS invokes XmlUI onClick handlers as (player, value, id), where `player` is
---the clicking Player instance -- NOT the (obj, player_color, alt_click) shape
---3D-object buttons use. Same convention as onDecisionBtn1, and the colour is
---mapped to a seat the same way.
---
---🔴 ONLINE IT FLIPS THE CLICKER'S OWN SEAT AND NOBODY ELSE'S. The label shows
---both settings, which invites reading the button as a global switch; online it
---is not, and a player must not be able to silence their opponent's reactions.
---
---🔴 IN HOT SEAT IT FLIPS BOTH, AND THAT IS A CORRECTION RATHER THAN A
---CONVENIENCE. It flipped only the clicker's seat there too until the S32 review
---measured what that does, and the answer is: nearly nothing useful, and one
---actively misleading thing.
---
--- * `Bridge.switch_seat_for_player` moves the single human to whichever seat is
---   ACTING. Reaction windows are raised at the OTHER seat almost by definition
---   (the damage windows ask the defender, `enemy_defeated` asks the killer's
---   opponent, `spell_play` asks the non-caster). So the seat you are sitting at
---   is systematically not the seat being interrupted, and a per-clicker flip
---   could essentially never switch off the prompts you are actually getting.
--- * Worse, the suppression notice tells the reader "turn them back on with the
---   Reactions button" — and in hot seat that notice reaches them while they are
---   sitting at the OTHER colour, so following the instruction switched off a
---   second seat and reported the opposite of what it promised. MEASURED:
---   `P1:ON P2:OFF` plus one press became `P1:OFF P2:OFF`.
---
---With one human there is no privacy to protect and no second person whose
---setting could be hijacked, so "do I want to be interrupted" is one preference
---and the button now sets it. Online the per-seat model is untouched.
---
---`UI_Engine.toggle_swift_prompts(pk)` remains the engine entry point and always
---flips exactly the seat it is given.
---
---⚠️ AN UNATTRIBUTABLE CLICK CHANGES NOTHING, and says so to the clicker rather
---than guessing. A human seated at a non-player colour (Grey after a fresh
---save-reload is the realistic case) has no seat to flip, and picking one for
---them would silently change a setting they cannot see themselves owning.
---@param player table|nil The clicking Player instance (has a `.color` field).
function onSwiftPromptsToggle(player)
    if player and Lesson and Lesson.on and Lesson.refuse("hud_toggle", { id = "swift" }) then
        return -- S244: the lesson keeps the reaction prompts off
    end
    local color = player and player.color or nil
    local seat = nil
    for _, pk in ipairs({ "player1", "player2" }) do
        local pdata = State.players and State.players[pk]
        if color and pdata and pdata.color == color then
            seat = pk
            break
        end
    end
    -- 🔴 pcall'd, for the reason Bridge.whisper's doc block spells out: TTS's
    -- broadcastToColor THROWS when nobody is seated at the colour, and an
    -- unattributable click is exactly the case where that is likeliest. This one
    -- cannot use Bridge.whisper -- it has a raw COLOUR and no player_key, which
    -- is the whole reason it is refusing.
    if not seat then
        if color and broadcastToColor then
            pcall(
                broadcastToColor,
                "Reaction prompts: this seat is not Player 1 or Player 2, so there is no setting to change.",
                color,
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        return
    end
    if State.hot_seat ~= false then
        -- One human, one preference. Flip the seat that was clicked and carry the
        -- other with it, so the two can never be left disagreeing by a mode that
        -- has no second player to disagree with.
        local now = UI_Engine.toggle_swift_prompts(seat)
        local other = (seat == "player1") and "player2" or "player1"
        if State.swift_prompts_on(other) ~= now then
            UI_Engine.toggle_swift_prompts(other)
        end
        Bridge.whisper(
            seat,
            "Reaction prompts are now " .. (now and "ON" or "OFF") .. " for both seats (hot seat).",
            { r = 0.7, g = 1, b = 0.7 }
        )
        return
    end
    local now = UI_Engine.toggle_swift_prompts(seat)
    Bridge.whisper(
        seat,
        "Reaction prompts are now " .. (now and "ON" or "OFF") .. " for your seat.",
        { r = 0.7, g = 1, b = 0.7 }
    )
end

---S351 fix round (U4): the roster changed (a seat is a bot now, or a human again) while the Decks screen may be
---up: its halves read their roles again (DecksUI.repaint; with no human half left the decks are confirmed).
function UI_Engine.decks_follow_roster()
    local decks = rawget(_G, "DecksUI")
    if type(decks) == "table" and decks.repaint then
        pcall(decks.repaint)
    end
end

---S81 (BOT-f): engineBotToggleBtn -- flip the Blue seat between Human and Bot.
---
---The roster (`State.bot_players`) is a session property and is not saved; the
---vs-Bot MODE this sets (`Bot.vs_bot`, S81 F-7) is, so a vs-Bot save reloads
---as one. Turning the seat ON starts the bot's driver; turning it OFF leaves
---the loop idle. A prompt Blue already owes is repainted, so its buttons come
---back (Human) or give way to the thinking line (Bot).
---
---S81 F-6: WHO may flip it. With one human at the table (hot seat) that human
---may; with two seated, only Blue -- otherwise Red could hand the other
---human's seat to the bot (or take it back from them). A scripted call (no
---Player) is the session owner's driver and is allowed.
---@param player table|nil the clicking Player
function onBotSeatToggle(player)
    if player and Lesson and Lesson.on and Lesson.refuse("hud_toggle", { id = "bot_seat" }) then
        return -- S244: the lesson plays the opponent
    end
    local colour = nil
    pcall(function()
        colour = player and player.color
    end)
    -- S-D fix round: on an agent seat the human is Red, so the link's own gate
    -- (Red only while two players are seated) decides, not the Blue gate below.
    local agent_link = rawget(_G, "AgentLink")
    if State.is_remote and State.is_remote("player2") and type(agent_link) == "table" and agent_link.may_act then
        if agent_link.may_act(player) and agent_link.on_toggle then
            agent_link.on_toggle()
        end
        return
    end
    local blue = (State.players.player2 and State.players.player2.color) or "Blue"
    -- S193 F5: Blue left a locked online game -- Red may hand the empty seat
    -- to the bot (Blue takes it back from the toggle on return).
    local for_absent_blue = State.hot_seat == false and UI_Engine.red_may_seat_blue_bot(colour)
    if State.hot_seat == false and colour ~= nil and colour ~= blue and not for_absent_blue then
        printToAll(
            "[Bot] Only "
                .. blue
                .. " can switch the "
                .. blue
                .. " seat between Human and Bot while two players are seated.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        return
    end
    -- S152 fix round (A): on an agent seat the toggle is the take-over (the
    -- seat becomes the built-in bot); it never turns the agent's seat into a
    -- human silently, and never leaves the remote flag behind.
    -- S156 (S-D, task 9): with the link loaded the toggle opens the same
    -- confirm as the 90 s popup (Yes = the take-over), or the pairing panel
    -- when the seat is not paired; nothing changes until that choice.
    local link = rawget(_G, "AgentLink")
    if State.is_remote and State.is_remote("player2") and type(link) == "table" and link.on_toggle then
        link.on_toggle()
        return
    end
    if State.is_remote and State.is_remote("player2") and Bot and Bot.remote_take_over then
        Bot.remote_take_over("player2")
        UI.setAttribute("engineBotToggleBtn", "text", UI_Engine.bot_toggle_label())
        UI_Engine.paint_manual_toggle()
        local dr = State.pending_decision
        if dr and dr.player_key == "player2" and UI_Decision and UI_Decision.show then
            pcall(UI_Decision.show, dr)
        end
        printToAll("[Bot] Blue is now played by the bot for the rest of the game.", { r = 0.6, g = 0.85, b = 1 })
        UI_Engine.decks_follow_roster()
        return
    end
    local now = not (State.is_bot and State.is_bot("player2"))
    -- S156 (S-D, decision 7): a Blue seat with no level becomes the bot the
    -- menu calls Normal (key hard), never the dropped level; Easy stays Easy.
    if now and Bot and Bot.level and Bot.set_level and Bot.level("player2") == "normal" then
        Bot.set_level("player2", "hard")
    end
    if Bot and Bot.set_mode then
        Bot.set_mode(now)
    else
        if type(State.bot_players) ~= "table" then
            State.bot_players = {}
        end
        State.bot_players.player2 = now or nil
    end
    UI.setAttribute("engineBotToggleBtn", "text", UI_Engine.bot_toggle_label())
    -- S95 B2: a bot seat hides the manual-play button, a human seat brings it back.
    -- A confirm left open when Blue became the bot closes with it.
    UI_Engine.paint_manual_toggle()
    if now then
        -- S193: an online vote left open closes with it too.
        UI_Engine.close_manual_vote()
    end
    -- S193 F5: on a table that has been locked online the seat map is re-read
    -- at once -- the bot seat lifts the lock, so the table becomes one human
    -- and a bot (or, flipped back, the empty seat waits again). The repaint
    -- re-shows a prompt painted as "Waiting for ..." (it is the bot's now) and
    -- clears restrictions left from the online paint.
    if State.online_locked == true and UI_Decision and UI_Decision._repaint_seat_map then
        pcall(UI_Decision._repaint_seat_map)
    end
    local d = State.pending_decision
    if d and d.player_key == "player2" and UI_Decision and UI_Decision.show then
        pcall(UI_Decision.show, d)
    end
    UI_Engine.decks_follow_roster()
    if for_absent_blue and now then
        printToAll(
            "[Bot] "
                .. tostring(colour)
                .. " handed the empty "
                .. blue
                .. " seat to the bot. "
                .. blue
                .. " can take it back from the toggle on return.",
            { r = 0.6, g = 0.85, b = 1 }
        )
        return
    end
    printToAll("[Bot] Blue is now " .. (now and "played by the bot." or "a human seat."), { r = 0.6, g = 0.85, b = 1 })
end

-- ============================================================
-- Decision UI: interactive dialog for mulligan, bids, choices
-- ============================================================

UI_Decision = {}

local GAME_OVER_XML = [[
<!-- Game over overlay: winner announcement -->
<Panel id="gameOverOverlay"
    height="300" width="500"
    rectAlignment="MiddleCenter" offsetXY="0 0"
    color="#000000F0" outline="#FFD700"
    padding="20" active="false">
  <VerticalLayout spacing="16" childAlignment="MiddleCenter">
    <Text id="gameOverTitle"
        text="GAME OVER"
        color="#FFD700" fontSize="36" fontStyle="Bold"
        alignment="MiddleCenter" preferredHeight="50" />
    <Text id="gameOverWinner"
        text="Player 1 Wins!"
        color="#FF6B6B" fontSize="28" fontStyle="Bold"
        alignment="MiddleCenter" preferredHeight="50" />
    <Text id="gameOverReason"
        text="Mastery threshold reached"
        color="#AAAAAA" fontSize="18"
        alignment="MiddleCenter" preferredHeight="30" />
    <Button text="Dismiss" onClick="onGameOverDismiss"
        textColor="#FFFFFF" colors="#5a2727|#7a3737|#4a1717|#5a272788"
        fontStyle="Bold" fontSize="20"
        preferredWidth="200" preferredHeight="44" />
  </VerticalLayout>
</Panel>
]]

---Return the game-over overlay XML string. The old hot-seat handoff panel
---was removed once hot-seat auto-switching (Bridge.switch_seat_for_player)
---plus the bid-confirm dialog made it redundant.
---@return string
function UI_Decision.get_xml()
    return GAME_OVER_XML
end

-- =========================================================
-- Task B4: per-player prompt targeting
-- =========================================================
-- The enginePrompt panel is one GLOBAL XmlUI element -- in hot-seat play
-- that's fine (Bridge.switch_seat_for_player relocates the single human
-- before every prompt), but in a genuine two-human online game both players
-- see and can click every prompt, including ones that reveal hidden
-- information. _current_prompt_owner tracks which player_key the prompt
-- currently on screen belongs to (nil = no single owner / show to everyone)
-- so _show_hud_prompt can paint per-player visibility and
-- onDecisionBtn1/onDecisionBtn2 can reject a click from the wrong seat.
--
-- Set alongside EVERY _show_hud_prompt call site: UI_Decision.show's type
-- dispatch below, PLUS the five confirm dialogs (show_bid_confirm,
-- show_deploy_confirm, show_place_confirm, show_equip_confirm,
-- show_placement_confirm), the placement stage banner
-- (_show_placement_stage_banner), and _show_relic_source_prompt (reached
-- from set_relic_claim_selection) that call _show_hud_prompt directly and
-- never go through show() -- a fix living only in show() would miss all
-- seven.
--
-- Audit Item 5: show()'s type dispatch only assigns this ONCE a matching
-- handler has actually been found (see the `handler` lookup below) -- an
-- unrecognized type must change neither this nor the visibility it drives,
-- or it silently steals the click-gate owner out from under whatever
-- prompt is still on screen. The five confirm dialogs + the placement
-- stage banner already set this immediately before their own
-- _show_hud_prompt call, so they need no equivalent change.
local _current_prompt_owner = nil

---Every XmlUI panel that carries a per-player `visibility` restriction.
---
---A `visibility` attribute naming a colour NOBODY is seated at is visible to
---NOBODY, so every one of these ids needs the same three guarantees:
---  1. its CLEAR (hide / default-hide / onLoad) is UNCONDITIONAL -- a clear
---     gated on the same `State.hot_seat == false` as the write is a one-way
---     latch: paint under two seated humans, flip back to hot seat, and
---     nothing ever clears it again (see UI_Decision.hide's comment);
---  2. it is repainted when the SEAT MAP changes in EITHER direction (see
---     _repaint_prompt_visibility) -- the online -> hot-seat arm clears the
---     stale colour, the hot-seat -> online arm applies a restriction to a
---     panel that was painted unrestricted while only one human was seated
---     (otherwise a friend sitting down mid-game can read the panel listing
---     the other player's hand -- the Audit Item 6 leak, arrived at from the
---     other direction);
---  3. main.lua's onLoad resets all of them, because the runtime XmlUI
---     attribute survives a Global-script re-push while State.hot_seat does
---     not (State.init() re-forces true).
---Exported so main.lua's onLoad reset cannot drift from this list.
---@type string[]
UI_Decision.VISIBILITY_PANEL_IDS = {
    "enginePrompt",
    "engineSwiftReaction",
    "engineSpellPick",
    "engineDiscardPick",
    -- S193 (O6): the action menu's skill / relic / legacy panels.
    "engineSkills",
    "engineActiveRelics",
    "engineLegacies",
}

---Write `value` to the `visibility` attribute of every panel above.
---@param value string A seat colour, or "" for "visible to everyone"
local function _set_all_panel_visibility(value)
    for _, id in ipairs(UI_Decision.VISIBILITY_PANEL_IDS) do
        UI.setAttribute(id, "visibility", value)
    end
end

---Map a decision-owner player_key to its TTS seat colour, via the same
---State.players[pk].color forward mapping Bridge.switch_seat_for_player
---uses (there is deliberately only one such mapping in the codebase).
---@param player_key string|nil
---@return string|nil TTS colour, or nil when player_key is nil / unconfigured
local function _owner_seat_color(player_key)
    if not player_key then
        return nil
    end
    local pdata = State.players[player_key]
    return pdata and pdata.color or nil
end

---Resolve the current prompt's single owner colour, or nil when the prompt
---has no single owner: no player_key, a player_key with no configured
---colour, OR nobody currently seated at that colour (bot play / idle, per
---Bridge.switch_seat_for_player's own doc comment -- a live scenario, not a
---hypothetical, given Stage 3 is an AI bot opponent). Both
---_prompt_visibility_color (half 1, cosmetic) and _prompt_owner_ok (half 2,
---the click gate that actually enforces anything) derive from THIS so they
---can never disagree about what "no single owner" means. Disagreement is a
---deadlock: half 1 painting the panel visible to everyone while half 2
---keeps rejecting every colour leaves the decision actionable by nobody.
---@return string|nil
local function _prompt_owner_color()
    local color = _owner_seat_color(_current_prompt_owner)
    if not color then
        return nil
    end
    local seat = Player[color]
    if not (seat and seat.seated) then
        return nil
    end
    return color
end

---Resolve the enginePrompt visibility attribute for the prompt currently
---owned by _current_prompt_owner: the owner's seat colour when a human is
---actually seated there, otherwise "" (visible to everyone). Never emits a
---colour nobody is seated at -- that would make the panel invisible to
---BOTH players, turning a targeting fix into a silent game freeze.
---@return string
local function _prompt_visibility_color()
    return _prompt_owner_color() or ""
end

---S81 (BOT-l): the seat a prompt on screen belongs to, for the bot arms --
---the painted owner, else the pending decision's seat (die_roll and the claim
---order are painted owner-less but still carry one).
---@return string|nil
function UI_Decision.prompt_seat()
    if _current_prompt_owner then
        return _current_prompt_owner
    end
    local d = State.pending_decision
    return d and d.player_key or nil
end

---S81 (BOT-l): is the prompt on screen a bot seat's?
---@return boolean
function UI_Decision.bot_owns_prompt()
    local seat = UI_Decision.prompt_seat()
    return (seat ~= nil and State.is_bot and State.is_bot(seat)) == true
end

---Review R-S1 (ui part): is the prompt's seat ABSENT -- an online game (kept
---online by F2's State.online_locked) whose owning human has left their seat?
---Then the prompt is not opened to anyone: it reads "Waiting for <Color> to
---return to their seat", shows no buttons, and a coloured click is refused
---(_prompt_owner_ok). Scripted answers (no colour: the bot, the drivers) still
---go through, and handing the seat to the bot (a bot seat is never absent) or
---the manual-play vote is how the table moves on. Hot seat, a bot seat, and a
---build without Bridge.seat_absent all read false: the fall-open stays.
---@param pk string|nil defaults to the painted owner
---@return boolean
function UI_Decision.owner_absent(pk)
    pk = pk or _current_prompt_owner
    if State.hot_seat ~= false or pk == nil then
        return false
    end
    if State.is_bot and State.is_bot(pk) then
        return false
    end
    if not (Bridge and Bridge.seat_absent) then
        return false
    end
    local ok, absent = pcall(Bridge.seat_absent, pk)
    return ok and absent == true
end

---The text an absent seat's prompt shows everyone.
---@param pk string
---@return string
function UI_Decision.absent_text(pk)
    local colour = (State.players[pk] and State.players[pk].color) or tostring(pk)
    return "Waiting for " .. colour .. " to return to their seat"
end

---Whether the prompt on screen was last painted as an absent seat's. Read by
---_repaint_prompt_visibility to re-show the prompt when that changes.
UI_Decision._absent_painted = false

---Re-show whatever owns the prompt panel (the pending decision, or the
---placement confirm / banner), so an absent-seat paint is replaced by the real
---prompt when the seat is taken again, and the other way round. A confirm
---dialog that was open (bid / deploy / place / equip) is CANCELLED back to its
---step: its text and card handle are not kept anywhere it could be repainted
---from, and the cancel paths re-show the decision themselves.
function UI_Decision._reshow_current()
    if UI_Decision._placement_pending then
        pcall(UI_Decision.show_placement_confirm, UI_Decision._placement_pending)
        return
    end
    local confirms = {
        { UI_Decision.is_bid_confirm_active, UI_Decision.resolve_bid_confirm },
        { UI_Decision.is_deploy_confirm_active, UI_Decision.resolve_deploy_confirm },
        { UI_Decision.is_place_confirm_active, UI_Decision.resolve_place_confirm },
        { UI_Decision.is_equip_confirm_active, UI_Decision.resolve_equip_confirm },
    }
    for _, c in ipairs(confirms) do
        if c[1] and c[1]() then
            pcall(c[2], "cancel")
            return
        end
    end
    local d = State.pending_decision
    if d then
        pcall(UI_Decision.show, d)
        return
    end
    if State.placement and State.placement.stage and State.placement.stage ~= "done" then
        pcall(UI_Decision._show_placement_stage_banner)
    end
end

---The prompt the last refusal line was printed for (one line per prompt).
UI_Decision._bot_click_noted = nil

---S81 (BOT-l): one amber line per bot prompt when a human clicks on it.
---Shared with main.lua's two world-space button doors (`_drop_owner_ok`'s
---third return), which pass the decision's own seat, not whatever the HUD
---last painted.
---
---S81 F-10: the dedupe key. A decision is its own key (one line per table).
---A placement turn raises no decision, and keying it on `turn` alone meant
---only the FIRST bot placement turn of the game ever printed (turn flips
---1 <-> 2, so every later bot turn read as "already noted"): the key is the
---stage, the turn and the stage's placement count, which moves every turn.
---@param seat string|nil defaults to UI_Decision.prompt_seat()
function UI_Decision.note_bot_click(seat)
    local key = State.pending_decision
    local pl = State.placement
    if key == nil and pl and pl.stage and pl.stage ~= "done" then
        key = tostring(pl.stage) .. ":" .. tostring(pl.turn) .. ":" .. tostring(pl._stage_placements)
    end
    key = key or true
    if UI_Decision._bot_click_noted == key then
        return
    end
    UI_Decision._bot_click_noted = key
    seat = seat or UI_Decision.prompt_seat()
    local colour = (seat and State.players[seat] and State.players[seat].color) or tostring(seat)
    printToAll(
        "[Bot] That prompt belongs to " .. colour .. " (Bot), which answers it for itself. Your click was ignored.",
        { r = 1, g = 0.7, b = 0.4 }
    )
end

---S81 (BOT-l): the line the HUD shows while a bot seat decides.
---@param seat string
---@return string
function UI_Decision.bot_thinking_text(seat)
    local colour = (State.players[seat] and State.players[seat].color) or tostring(seat)
    -- S152 fix round (E5): an agent seat reads "Blue (Agent) is thinking...".
    -- S156 (S-D): with the link loaded, its clock ("... 0:42", "no answer for
    -- 1:30", "waiting for pairing").
    if State.is_remote and State.is_remote(seat) then
        local link = rawget(_G, "AgentLink")
        local text = type(link) == "table" and link.thinking_text and link.thinking_text(seat) or nil
        if type(text) == "string" then
            return text
        end
        return colour .. " (Agent) is thinking..."
    end
    -- S87: the level rides in the line: "Blue (Bot, Normal) is thinking..." (level key `hard`).
    return colour .. " (Bot, " .. UI_Engine.bot_level_word(seat) .. ") is thinking..."
end

---S81 (BOT-l): hide what a bot prompt's handler painted -- the pickers would
---list the bot's own hand or deck to the human, and nobody clicks any of it.
function UI_Decision.hide_bot_pickers()
    for _, id in ipairs({
        "engineSwiftReaction",
        "engineSpellPick",
        "engineDiscardPick",
        "engineSkills",
        "engineActiveRelics",
        "engineLegacies",
        "engineKnockback",
        "enginePromptModeCharge",
        "enginePromptModeShift",
        "enginePromptBtn1",
        "enginePromptBtn2",
    }) do
        UI.setAttribute(id, "active", "false")
    end
end

---Task B4 half 2: does `clicking_color` match the current prompt's owner?
---Always true in hot-seat play and whenever the prompt has no single owner
---(global decisions, an owner whose player_key maps to no configured
---colour, OR an owner whose colour is currently unseated -- see
---_prompt_owner_color) -- it is the half that actually enforces anything,
---so it must be spec-testable on its own, but it must resolve "no single
---owner" identically to the cosmetic half or the two deadlock each other.
---
---S31 -- THE FALL-OPEN IS DELIBERATE AND STAYS; what changed is its STAKE.
---Every other owner-routed prompt in this file (jinx_discard,
---andravons_protection, damage_absorb, swift_reaction) is a choice its owner
---makes for their OWN benefit, so falling open to whoever is actually seated
---only unblocks the game. `answered_by = "opponent"` is the first prompt whose
---whole point is that the choice be made AGAINST the caster: the local
---`asker(slot)` inside Phases._walk_target_slots hands the OTHER player_key to
---Phases._prompt_spell_slot_choice, which writes it to `player_key` on the
---pending decision -- the single field every gate here reads. With nobody
---seated at that colour (Stage 3's bot opponent, or a disconnect) the caster
---answers their own penalty.
---
---Tightening THIS predicate is not the fix: it deadlocks all four prompts
---above, none of which has an alternate answerer, and nobody has decided the
---rules question (who chooses when the opponent is absent?). What the
---fall-open owes instead is DISCLOSURE, and that lives in _paint_seat_cue:
---the declared owner's badge stays on screen and one chat line names the seat
---that should have answered.
---@param clicking_color string|nil
---@return boolean
---S244: what a HUD click is, for Lesson.permits: the button ("btn1", "btn2",
---or nil for any other prompt button), the decision type under it, and which
---UI-local confirm (if any) that button would answer -- the same precedence
---onDecisionBtn1 dispatches in.
---@param button string|nil
---@return table
function UI_Decision.lesson_click_detail(button)
    local d = State.pending_decision
    local sub = nil
    if UI_Decision._placement_pending then
        sub = "placement_confirm"
    elseif UI_Decision.is_bid_confirm_active and UI_Decision.is_bid_confirm_active() then
        sub = "bid_confirm"
    elseif UI_Decision.is_deploy_confirm_active and UI_Decision.is_deploy_confirm_active() then
        sub = "deploy_confirm"
    elseif UI_Decision.is_place_confirm_active and UI_Decision.is_place_confirm_active() then
        sub = "place_confirm"
    elseif UI_Decision.is_equip_confirm_active and UI_Decision.is_equip_confirm_active() then
        sub = "equip_confirm"
    elseif Bridge and Bridge._charge_armed and d and Bridge._charge_armed.decision == d then
        sub = "charge_armed"
    end
    return { button = button, type = d and d.type or nil, sub = sub }
end

local function _prompt_owner_ok(clicking_color)
    -- S244: in a lesson a player's click on a HUD prompt button is the step's
    -- only when the step allows it (onDecisionBtn1/2 name their button and the
    -- confirm under it first). A refused click changes nothing. Scripted calls
    -- (no colour) and every click outside a lesson pass untouched.
    local lesson_button = UI_Decision._lesson_button
    UI_Decision._lesson_button = nil
    if clicking_color and Lesson and Lesson.on then
        if Lesson.refuse("hud", UI_Decision.lesson_click_detail(lesson_button)) then
            return false
        end
    end
    -- S81 (BOT-l): a BOT seat answers its own prompts. A human's click on one
    -- is ignored with one amber line -- in hot seat too, which is the bot
    -- game's own configuration (one human at the table), so this arm runs
    -- FIRST. Only a coloured click is refused: the bot and the S68 drivers
    -- call these handlers with no Player at all.
    if clicking_color and UI_Decision.bot_owns_prompt() then
        UI_Decision.note_bot_click()
        return false
    end
    if State.hot_seat ~= false then
        return true
    end
    -- Review R-S1: an ABSENT seat's prompt (sticky online, owner gone) is not
    -- opened to the remaining human. Before the fall-open below, which would
    -- otherwise hand it to them. A scripted call (nil colour) still answers.
    if clicking_color ~= nil and UI_Decision.owner_absent() then
        return false
    end
    local color = _prompt_owner_color()
    if not color then
        -- Fall open: no single owner, an owner with no configured colour, or
        -- an owner whose colour nobody occupies. See the doc comment above for
        -- why `answered_by` makes the third arm consequential.
        return true
    end
    -- S193: a click with NO colour is refused online while the owner is
    -- seated -- the one place this gate is stricter than Bridge.seat_ok
    -- (which lets a nil colour through). ui_spec pins it ("is a no-op when
    -- called with no arguments", and the arg2-shape guard): a click that
    -- cannot say who made it must not answer a seated player's prompt.
    --
    -- Review R-D5 / R-S5: this difference from the world doors is DELIBERATE
    -- and stays. The world doors (main.lua's _drop_owner_ok, the dice gate,
    -- Bridge.seat_ok) let a nil colour through because their nil-colour
    -- callers are real: the bot and the S68/agent drivers move objects and
    -- answer through those doors with no Player. The HUD buttons never get a
    -- nil colour from TTS -- a real click always carries the clicking Player --
    -- so a nil here is a script, and a script must not answer a seated human's
    -- prompt. The bot's nil-colour calls are unaffected: a bot seat is not a
    -- seated human, so its own prompts fell open above.
    if clicking_color == nil then
        return false
    end
    -- The seat part is the shared predicate (S193 stage 1). ui_spec runs with
    -- Bridge = nil, so the comparison it makes is the fallback.
    if Bridge and Bridge.seat_ok then
        return (Bridge.seat_ok(clicking_color, _current_prompt_owner)) == true
    end
    return clicking_color == color
end

-- ============================================================
-- S25 Stage C: the seat-identity cue
-- ============================================================
--
-- THE FAILURE THIS EXISTS FOR. One melee exchange raised TWO
-- andravons_protection prompts -- both players held the legacy and damage
-- flowed both ways. The prompts were textually identical, the hot-seat
-- hand-off between them was invisible, and the user answered them
-- differently believing they had answered one prompt twice. The result was a
-- detailed and convincing bug report against entirely correct code.
--
-- Two halves, both applied in _show_hud_prompt -- the single chokepoint every
-- prompt reaches, INCLUDING the seven sites that bypass UI_Decision.show (the
-- five confirm dialogs, _show_placement_stage_banner and
-- _show_relic_source_prompt). Both are gated on _prompt_owner_color, the SAME
-- resolution _prompt_visibility_color and _prompt_owner_ok share, so the cue
-- can never name a seat those two do not enforce (see _paint_seat_cue, which
-- also explains why the gate is online-only):
--
--   1. A BADGE element saying whose question is on screen. Deliberately a
--      separate XmlUI element and not a prefix on the prompt text -- and as of
--      C#7 (2026-08-14) it is the ONLY thing that names the seat on an owned
--      prompt. Twelve builders further down used to bake a player number into
--      their own sentence and the placement banner wrote "Player 1 (Red)" in
--      full, so the panel double-named every seat; those are stripped, the
--      badge is where the seat lives, and the three deliberately owner-less
--      prompts below are the only ones that still say it in words. Its clear is
--      UNCONDITIONAL, for the same reason the visibility attribute's is: a
--      latched badge naming the wrong seat is the identical bug class, and
--      worse than a latched visibility because it actively misleads rather
--      than merely hides. Every clear goes through
--      UI_Decision.clear_seat_badge -- six paths need one, and hand-copying
--      the pair of setAttribute literals is exactly the drift
--      UI_Decision.VISIBILITY_PANEL_IDS is exported to prevent.
--
--   2. A broadcastToAll TOAST on the hand-off. This is the actual fix -- a
--      player watching the table rather than the HUD still learns the
--      question moved. It fires ONLY when the owner really changes, because a
--      toast per repaint (confirm dialogs, re-shows after a cancel, decision
--      queue drains) would be worthless inside one turn.
--
-- Why the toast cannot be left to Bridge.switch_seat_for_player's chat line:
-- that function returns early when the target colour is already seated, i.e.
-- it prints NOTHING in a two-seated-human game -- the exact game where the
-- players cannot see each other's screens.
--
-- The three deliberately owner-less prompts (die_roll,
-- setup_bid_tiebreak_roll, end_phase_claim_order) already resolve
-- _current_prompt_owner to nil in UI_Decision.show, so they get no badge and
-- raise no toast without needing to be named again here.

--- Last badge label painted, or nil when the badge is cleared. Readable via
--- UI_Decision.get_seat_badge(): UI.setAttribute is asynchronous, so a
--- getAttribute in the same exec returns the PREVIOUS value and neither a
--- spec nor a live in-TTS scenario can read the badge back off the panel.
---@type string|nil
local _seat_badge_label = nil

--- Cue key of the last prompt that RAISED a chat line. S31: the owner's
--- player_key, suffixed when that owner's seat was EMPTY at paint time,
--- because the two cases say opposite things ("this is yours" vs "nobody is
--- at that seat") and a seat filling or emptying under a live prompt is
--- exactly when the other one becomes the true statement -- see
--- _paint_seat_cue and _repaint_prompt_visibility, which is the only place
--- that can observe the flip.
---
--- NOT reset by an owner-less prompt for the SAME seat: P1 -> die_roll(P1) ->
--- P1 is not a hand-off (the question never left that seat), and re-arming
--- there would re-toast on the way back, on the single most common
--- interleaving in the game. An owner-less prompt is NOT seat-neutral, though:
--- main.lua's decision hook moves the hot-seat human on ANY player_key, so
--- one naming a DIFFERENT seat (a die_roll for the other player;
--- end_phase_claim_order since S50 CA-12) does hand the seat off, and
--- UI_Decision.show's owner-less branch resets this then. Also deliberately not
--- reset by UI_Decision.hide(), which runs on
--- every resolve -- that would restore the per-repaint spam exactly.
---@type string|nil
local _seat_toast_owner = nil

---Badge label and tint for a decision owner.
---@param player_key string|nil
---@return string label, string hex, table rgb
local function _seat_badge_for(player_key)
    local is_p2 = player_key == "player2"
    local color = _owner_seat_color(player_key)
    local label = "P" .. (is_p2 and "2" or "1") .. (color and (" " .. color) or "")
    if is_p2 then
        return label, "#6BA3FF", { r = 0.42, g = 0.64, b = 1 }
    end
    return label, "#FF6B6B", { r = 1, g = 0.42, b = 0.42 }
end

-- REMOVED in C#7: _seat_banner_label, the long-form "Player 2 (Blue)" prefix
-- the placement stage banner used to write. Its whole job was to keep that
-- prefix agreeing with the badge beside it; the banner no longer names the
-- seat at all, so there is nothing left to agree. Deleted rather than left
-- unused -- the build concatenates every module into one chunk and the shared
-- top-level local budget is already near 200.

---Clear the badge: the XmlUI element AND the upvalue behind
---UI_Decision.get_seat_badge(). THE SINGLE WRITER, for the same reason
---UI_Decision.VISIBILITY_PANEL_IDS is exported ("so main.lua's onLoad reset
---cannot drift from this list") -- six paths clear this badge (main.lua's
---onLoad, UI_Decision.hide(), _paint_seat_cue's owner-less branch, and the
---THREE placement paths that hide enginePrompt directly), and writing them as
---hand-copied setAttribute literals is exactly the drift that list exists to
---prevent. Three of the six forgot _seat_badge_label entirely, so
---get_seat_badge() -- which the in-TTS harness reads BECAUSE setAttribute is
---async and a same-exec getAttribute returns the PREVIOUS value -- kept
---reporting a label for a prompt that was no longer on screen. Nothing was
---visible (the badge is a child of the hidden panel), so the only symptom was
---a scenario asserting "no badge after placement" passing or failing on
---history.
---
---Deliberately does NOT reset _seat_toast_owner. hide() runs on every single
---resolve; re-arming the toast there restores the per-repaint spam the
---hand-off guard exists to prevent. Re-arming is UI_Decision.reset_seat_cue's
---job and only onLoad (and specs) call that.
function UI_Decision.clear_seat_badge()
    UI.setAttribute("enginePromptOwner", "text", "")
    UI.setAttribute("enginePromptOwner", "active", "false")
    _seat_badge_label = nil
    -- S193: the waiting line goes wherever the prompt goes -- every path that
    -- takes the prompt down comes through here. _show_hud_prompt repaints it
    -- AFTER _paint_seat_cue, so a clear from the cue never wins over a paint.
    UI_Decision.clear_waiting()
end

---Paint (or clear) the badge, and say once whose question is on screen.
---Called from _show_hud_prompt only. THREE cases, not two:
---
---  1. NOTHING TO NAME -> clear. Either no owner at all
---     (_current_prompt_owner is nil: die_roll, setup_bid_tiebreak_roll,
---     end_phase_claim_order), or online play with an owner whose player_key
---     maps to no configured colour. This branch used to test only
---     `_current_prompt_owner ~= nil`, which made the badge a THIRD "is this
---     prompt owned" predicate beside _prompt_visibility_color (half 1) and
---     _prompt_owner_ok (half 2), disagreeing with both: a bare "P2" badge
---     over a panel half 1 had opened to everyone.
---
---  2. THE OWNER CAN ANSWER -> badge + "the prompt on screen is yours". Their
---     colour is seated, or this is hot-seat play (where none of the three
---     predicates consults seating at all -- see the asymmetry note below).
---
---  3. S31: THE OWNER'S COLOUR IS CONFIGURED BUT UNSEATED -> badge + "nobody
---     is at that seat". A disconnect, or Stage 3's bot opponent.
---     _prompt_owner_color() is nil here, so half 1 paints "" and half 2
---     accepts every colour: the OTHER human answers. S25 Stage C cleared the
---     badge in this case, on the argument that "P2 Blue" plus a toast reading
---     "the prompt on screen is yours" tells the one person who CAN answer the
---     opposite. That argument was about the TOAST TEXT -- blanking the badge
---     also threw away the only thing on screen that said whose question it
---     was, which is affordable exactly as long as every owner-routed prompt
---     is a choice made for its owner's own benefit. `answered_by = "opponent"`
---     (the local asker() in Phases._walk_target_slots) breaks that: the caster
---     can now be answering a question aimed AT them. So the badge stays and
---     the message says what actually happened. Half 2's fall-open is
---     unchanged and must stay unchanged -- see _prompt_owner_ok.
---
---BOTH SEAT-MAP ARMS ABOVE ARE ONLINE ONLY (case 1's second arm and case 3),
---and that is not a weakening -- it is what "agree with the other two" means
---here. Neither of the other predicates consults
---_prompt_owner_color at all in hot-seat play: _prompt_owner_ok short-circuits
---to true on `State.hot_seat ~= false` (its FIRST line), and the visibility
---write in _show_hud_prompt sits inside `if State.hot_seat == false`. There is
---therefore nothing in hot-seat play for the badge to disagree WITH, and one
---human answering for both seats is never told "this is not yours" -- they are
---both. Meanwhile hot seat is the regime this cue was built for (the
---andravons_protection double-prompt was a hot-seat game) and the regime where
---a seat is routinely unoccupied by construction: Bridge.switch_seat_for_player
---relocates the single human on the line immediately before this paint, and TTS
---surfaces a completed colour change through the onPlayerChangeColor callback
---(this file subscribes to it), i.e. NOT synchronously. Gating the hot-seat
---badge on `Player[color].seated` would blank it at precisely the hand-off
---moment it exists to announce.
local function _paint_seat_cue()
    local pk = _current_prompt_owner
    local online = State.hot_seat == false
    -- The DECLARED owner's colour, straight off the pending decision's
    -- player_key -- deliberately not _prompt_owner_color(), which folds
    -- "nobody is sitting there" into the same nil and so cannot tell case 1
    -- from case 3.
    local declared_color = _owner_seat_color(pk)
    if not pk or (online and not declared_color) then
        UI_Decision.clear_seat_badge()
        return
    end
    -- Case 3: the seat is real but empty, so _prompt_owner_ok has already
    -- fallen open to every colour and somebody else is about to answer.
    local fell_open = online and not _prompt_owner_color()
    local label, hex, rgb = _seat_badge_for(pk)
    -- S81 F-4: a BOT seat's prompt is not handed to anyone. The badge names
    -- the seat as the bot's ("P2 Blue (Bot)") and nothing is broadcast -- the
    -- old "SEAT HAND-OFF -- P2 Blue: the prompt on screen is yours" told the
    -- one human at the table to answer a prompt the click gate refuses them.
    -- The toast key still moves, so the seat's first prompt after a toggle
    -- back to Human announces the hand-off again.
    if State.is_bot and State.is_bot(pk) then
        -- S163 (live drive 1, L2): a remote seat is a bot seat whose choices a
        -- chat agent makes: "P2 Blue (Agent)", and "(Bot)" again after a switch.
        local agent = State.is_remote and State.is_remote(pk)
        local bot_label = label .. (agent and " (Agent)" or " (Bot)")
        UI.setAttribute("enginePromptOwner", "text", bot_label)
        UI.setAttribute("enginePromptOwner", "color", hex)
        UI.setAttribute("enginePromptOwner", "active", "true")
        _seat_badge_label = bot_label
        _seat_toast_owner = pk .. "|bot"
        return
    end
    -- 🔴 S31 review round, and the resolution of a genuine design conflict --
    -- read this before "fixing" either half back.
    --
    -- The badge is NOT painted in case 3. That is S25 Stage C's rule kept
    -- deliberately intact: when the declared owner's seat is empty,
    -- _prompt_owner_ok has already fallen open to every colour, so the seated
    -- player is the ONE PERSON who can answer -- and a "P2 Blue" badge tells
    -- that person the prompt is somebody else's, which is the opposite of what
    -- they must do. spec/ui_spec.lua:7566 states the rule with its reasoning.
    --
    -- What S31 adds is the MESSAGE below, not a badge. The review found that
    -- `answered_by = "opponent"` (Phases._walk_target_slots' asker) is the first
    -- prompt in this engine whose entire purpose is that the choice be made
    -- AGAINST the caster -- every other opponent-owned prompt is a choice the
    -- owner makes for their own benefit, so falling open there merely unblocks
    -- the game, while falling open HERE inverts a rule with nothing printed.
    -- The broadcast says "open to whoever answers it", which is true under both
    -- readings and contradicts neither.
    if fell_open then
        UI_Decision.clear_seat_badge()
    else
        UI.setAttribute("enginePromptOwner", "text", label)
        UI.setAttribute("enginePromptOwner", "color", hex)
        UI.setAttribute("enginePromptOwner", "active", "true")
        _seat_badge_label = label
    end
    -- Keyed on the message, not just the owner: the same owner reads
    -- differently once their seat empties or fills, and _repaint_prompt_
    -- visibility runs this again on exactly those seat-map callbacks.
    -- Review R-S1: an ABSENT seat's prompt is not open to anyone (see
    -- UI_Decision.owner_absent), so the fell-open line would be false there.
    local absent = fell_open and UI_Decision.owner_absent(pk)
    local cue_key = pk .. (absent and "|absent" or (fell_open and "|unseated" or ""))
    if cue_key ~= _seat_toast_owner then
        _seat_toast_owner = cue_key
        -- Silenced while the in-TTS harness is running. This paint sits in
        -- _show_hud_prompt, the chokepoint EVERY harness scenario reaches, and
        -- the scenarios alternate seats by design -- so `run_test all` buried
        -- its own result output under a wall of "SEAT HAND-OFF" broadcasts.
        -- Gated here rather than stubbed per-scenario because there are ~40
        -- scenarios and only two of them stub broadcastToAll; a gate cannot be
        -- forgotten by the next one.
        if broadcastToAll and not (TestRunner and TestRunner._running) then
            local msg = "SEAT HAND-OFF — " .. label .. ": the prompt on screen is yours."
            if absent then
                msg = "SEAT EMPTY — " .. label .. " is not seated; the game waits for them to return."
            elseif fell_open then
                msg = "SEAT EMPTY — " .. label .. " is not seated; this prompt is open to whoever answers it."
            end
            pcall(broadcastToAll, msg, rgb)
        end
    end
end

---The badge label currently painted, or nil when the badge is cleared.
---@return string|nil
function UI_Decision.get_seat_badge()
    return _seat_badge_label
end

---Forget both cue trackers. Called from main.lua's onLoad (the runtime XmlUI
---attribute survives a Global-script re-push while these upvalues do not, so
---the badge could otherwise come back stale with nothing to clear it), and by
---specs / in-TTS scenarios that need the toast re-armed.
function UI_Decision.reset_seat_cue()
    _seat_badge_label = nil
    _seat_toast_owner = nil
end

-- ============================================================
-- S193 (2.2 / 6.12): the waiting line for the seat that is NOT asked
-- ============================================================
--
-- Online the owned prompt is visible to its owner only, so the other player
-- used to see nothing at all (or, for the roll prompts, the owner's text on a
-- banner with no button). engineWaiting gives that seat one line saying what
-- the owner is doing.
--
-- A REACTION WINDOW GETS THE GENERIC LINE ONLY (owner ruling 2026-12-06,
-- docs/decisions.md; before it the line was hidden). A reaction prompt
-- (swift_reaction, andravons_protection, damage_absorb, retaliation_offer,
-- ...) is raised only when its seat CAN react, so any line shown for it tells
-- the other seat that a reaction is open. The owner accepted that: with
-- nothing on screen the waiting player took the game for frozen. What is
-- still kept back is WHAT the reaction is: every type in WAITING_GENERIC
-- reads WAITING_GENERIC_TEXT ("Waiting for the other player"), never a card,
-- a skill or a kind of reaction. The texts stay an ALLOWLIST, so a type nobody
-- listed -- a reaction added later -- paints nothing until it is listed.
--
-- Legacies._tell_damage_waiting (effects/legacies.lua) additionally tells the
-- other seat "Waiting for <seat>: a reaction to the damage" when an
-- andravons_protection prompt holds their damage (a LEGACY, face up from the
-- start of the game). Do not generalise that named line to a reaction that
-- can come from a hand.
--
-- The one wider rule: during an activation, an `action_*` prompt of the
-- ACTIVATING seat (its target pickers, its skill steps) reads "Blue is
-- activating <unit>", the line the other seat already had for the action menu,
-- so the line does not flicker on every sub-step. A prompt of the other seat
-- (an `answered_by = "opponent"` slot) is not the activating seat's and paints
-- nothing. A reaction prompt of either seat reads the generic line, never
-- "is activating" -- and so does a SWIFT's own slot prompt (its target picker),
-- which runs before the cast is committed and can be cancelled with nothing
-- public (S222 second fix pass, D1: UI_Decision._is_swift_slot_prompt). A
-- prompt before a cast is committed never names the card to the other seat.

---The one line a reaction prompt paints for the other seat.
UI_Decision.WAITING_GENERIC_TEXT = "Waiting for the other player"

---Reaction prompts: these paint WAITING_GENERIC_TEXT and nothing more specific.
UI_Decision.WAITING_GENERIC = {
    swift_reaction = true,
    proactive_swift_window = true,
    andravons_protection = true,
    damage_absorb = true,
    divine_retribution = true,
    calderas_fist = true,
    retaliation_offer = true,
    overwatch = true,
    spell_immunity = true,
    deaths_whisper = true,
    call_the_fallen = true,
    last_wail = true,
    jinx_discard = true,
    persist = true,
    distract = true,
    sentinel = true,
    warding_insight = true,
    catalyst = true,
    -- S204: Syphon / Harvest (a Harvest offer would name a card in the hand)
    optional_discard = true,
    soul_sacrifice = true,
    convoke_fallen = true,
    relentless_surge = true,
    echo_of_sarstan = true,
    liastrum_transmuter = true,
    hammerhafts_heritage_draw = true,
    concurrent_trigger_side = true,
    concurrent_trigger_order = true,
    -- S290: raised only when the seat's hand holds Back for More or a spell for Liastrum Transmuter
    defeat_effect_order = true,
}

---What the owner is doing, by prompt type: a string (after "<Colour> is ") or
---a function(d) returning one. The allowlist (see above).
UI_Decision.WAITING_TEXTS = {
    mulligan = "deciding on a mulligan",
    setup_bid = "bidding",
    initiative_bid_challenger = "bidding",
    initiative_bid_holder = "bidding",
    setup_bid_choice = "choosing initiative or the deployment corner",
    deployment_zone_choice = "choosing a deployment corner",
    deploy_order = "choosing who deploys first",
    action_first_activator = "choosing who activates first",
    deploy_select = "deploying",
    deploy_place = "deploying",
    deploy_equip_select = "deploying",
    deploy_equip_target = "deploying",
    deploy_swap_source = "deploying",
    deploy_swap_target = "deploying",
    action_select_unit = "choosing a unit to activate",
    end_phase_claim_order = "choosing who claims relics first",
    relic_claim = "claiming a relic",
    setup_bid_tiebreak_roll = function(d)
        local label = d.context and d.context.label
        if label == "TERRAIN ORDER" then
            return "rolling for terrain order"
        end
        return "rolling to break the bid tie"
    end,
    die_roll = function(d)
        local ctx = d.context or {}
        local text = "rolling the d20"
        if ctx.attacker_card and ctx.target_card then
            text = text .. " (" .. ctx.attacker_card .. " → " .. ctx.target_card .. ")"
        elseif ctx.attacker_card then
            text = text .. " (" .. ctx.attacker_card .. ")"
        end
        return text
    end,
}

---The line painted for the waiting seat, last paint (nil = hidden). Readable
---by specs and the in-TTS harness, since setAttribute is asynchronous.
UI_Decision._waiting_label = nil

---The unit name of the current activation, when `owner_pk` is activating it.
---@param owner_pk string
---@return string|nil
function UI_Decision._activating_unit_name(owner_pk)
    local act = State.current_activation
    local unit = act and State.units and State.units[act.unit_id]
    if not unit or unit.owner ~= owner_pk then
        return nil
    end
    return unit.card_name or tostring(act.unit_id)
end

---S222 second fix pass (D1): is `d` a slot prompt (`action_select_spell_*`) of a SWIFT card? A swift is only ever
---cast as a reaction, and its slot prompts run before the cast commits.
---@param d table
---@return boolean
function UI_Decision._is_swift_slot_prompt(d)
    if type(d.type) ~= "string" or d.type:find("^action_select_spell_") == nil or type(d.context) ~= "table" then
        return false
    end
    local c = CARD_DB and CARD_DB[d.context.card_name or ""]
    return c ~= nil and c.card_type == "swift"
end

---What `owner_pk` is doing, for the other seat, or nil for "paint nothing".
---Reads the pending decision; with none, the placement turn (terrain, husks,
---the husk arbitration confirm).
---@param owner_pk string|nil
---@return string|nil
function UI_Decision.waiting_text(owner_pk)
    if owner_pk ~= "player1" and owner_pk ~= "player2" then
        return nil
    end
    local colour = (State.players[owner_pk] and State.players[owner_pk].color) or owner_pk
    local d = State.pending_decision
    local doing = nil
    if d == nil then
        local pending = UI_Decision._placement_pending
        local stage = State.placement and State.placement.stage
        if pending and pending.requires_arbitration then
            doing = "checking your husk placement"
        elseif pending and pending.kind == "husk" then
            doing = "placing a husk"
        elseif pending then
            doing = "placing terrain"
        elseif stage == "husks" then
            doing = "placing a husk"
        elseif stage and stage ~= "done" then
            doing = "placing terrain"
        end
    elseif UI_Decision.WAITING_GENERIC[d.type] then
        return UI_Decision.WAITING_GENERIC_TEXT
    elseif d.type == "ability_choice" then
        -- S200: the activating seat's own choice (Stance, at its activation
        -- start) reads like its action prompts; any other seat's choice is a
        -- reaction and reads the generic line.
        local name = UI_Decision._activating_unit_name(owner_pk)
        local actx = type(d.context) == "table" and d.context or {}
        local adata = type(actx.data) == "table" and actx.data or {}
        if actx.source == "Spellbreaker" and type(adata.spell) == "string" then
            -- S206: the caster waits on a public reaction (the Hunter is on the
            -- board, the spell was just played): name both.
            doing = "deciding whether to answer " .. adata.spell .. " with Spellbreaker"
        elseif actx.source == "Bloodboil" then
            -- S207: the card is already discarded (public): which ally attacks.
            doing = "choosing which ally attacks with Bloodboil"
        elseif actx.source == "Stone's Dominance" then
            doing = "deciding whether to draw a card (Stone's Dominance)"
        elseif actx.source == "Swap attachments" then
            -- S234: the deploy swap's two named picks (Phases.SWAP_CHOICE_SOURCE)
            -- read like its pickers
            doing = "deploying"
        elseif actx.source == "Salvage the Flesh" then
            doing = "choosing which ally recovers 2 health (Salvage the Flesh)"
        elseif actx.source == "Whispers from the Epitaph" and adata.step == "keep" then
            -- S222 fix round (R7): the cards looked at are the caster's secret; the step is not
            doing = "choosing a card to keep (Whispers from the Epitaph)"
        elseif actx.source == "Whispers from the Epitaph" and adata.step == "reveal" then
            doing = "choosing a card to reveal (Whispers from the Epitaph)"
        elseif actx.source == "Whispers from the Epitaph" and adata.step == "discard" then
            doing = "choosing which revealed card you discard, if any (Whispers from the Epitaph)"
        elseif not name then
            return UI_Decision.WAITING_GENERIC_TEXT
        else
            doing = "activating " .. name
        end
    elseif UI_Decision._is_swift_slot_prompt(d) then
        -- S222 second fix pass (D1): a swift's own prompts (its target, mode ... pickers) come BEFORE the cast is
        -- committed and can be cancelled with nothing public (SpellsSwift's pick_opts.on_cancel): the reaction's
        -- generic line, in either seat's pass -- never the card, and never a line that vanishes mid-reaction.
        return UI_Decision.WAITING_GENERIC_TEXT
    else
        local entry = UI_Decision.WAITING_TEXTS[d.type]
        if type(entry) == "function" then
            doing = entry(d)
        elseif type(entry) == "string" then
            doing = entry
        elseif type(d.type) == "string" and d.type:sub(1, 7) == "action_" then
            local name = UI_Decision._activating_unit_name(owner_pk)
            if name then
                doing = "activating " .. name
            end
        end
    end
    if not doing then
        return nil
    end
    return colour .. " is " .. doing
end

---S193 (6.12): is a roll prompt (die_roll, the roll-off, the claim order)
---painted as `seat`'s own, with its badge? Online, owned by that seat, and the
---seat is seated (a fell-open prompt has no badge, so its sentence keeps the
---seat name).
---@param seat string|nil
---@return boolean
function UI_Decision._roll_prompt_owned(seat)
    return State.hot_seat == false and seat ~= nil and _current_prompt_owner == seat and _prompt_owner_color() ~= nil
end

---Hide the waiting line (UNCONDITIONAL, like every visibility clear here).
function UI_Decision.clear_waiting()
    UI.setAttribute("engineWaiting", "active", "false")
    UI.setAttribute("engineWaiting", "visibility", "")
    UI_Decision._waiting_label = nil
end

---@return string|nil the waiting line on screen, or nil
function UI_Decision.get_waiting()
    return UI_Decision._waiting_label
end

---Paint (or hide) the waiting line for the prompt on screen. Online only,
---only when the owner is a seated human (the same _prompt_owner_color the
---prompt's own visibility uses, so the two never disagree), never for a bot
---seat (its prompt already says "is thinking" to everyone), and visible only
---to the OTHER seat's colour.
function UI_Decision._paint_waiting()
    local owner = _current_prompt_owner
    local text, other_colour = nil, nil
    if State.hot_seat == false and owner and _prompt_owner_color() and not UI_Decision.bot_owns_prompt() then
        local other = (owner == "player1") and "player2" or "player1"
        other_colour = State.players[other] and State.players[other].color
        if other_colour then
            text = UI_Decision.waiting_text(owner)
        end
    end
    if not text then
        UI_Decision.clear_waiting()
        return
    end
    UI.setAttribute("engineWaitingText", "text", text)
    UI.setAttribute("engineWaiting", "visibility", other_colour)
    UI.setAttribute("engineWaiting", "active", "true")
    UI_Decision._waiting_label = text
end

---Audit Item 4: closes the TIME-OF-CHECK gap between paint and click.
---_prompt_visibility_color() (half 1) runs once at PAINT time; _prompt_owner_ok
---(half 2) re-runs at CLICK time. Sharing a predicate closes the VALUE gap
---(what "no single owner" means) but not the TIME gap: if the owner's seat
---changes BETWEEN those two moments -- a disconnect, a colour swap -- the
---panel keeps showing the stale colour while the click gate has already
---fallen open (or shut) to match the new seat map. Since nobody is that
---stale colour anymore, the panel becomes visible to NOBODY: a silent
---freeze, not merely a wrong-owner click. Re-running the SAME write
---_show_hud_prompt uses whenever the seat map changes keeps the two in
---sync. Online play only (State.hot_seat == false) and only when a
---decision is actually pending -- hot-seat play never writes this
---attribute at all (see _show_hud_prompt), so there's nothing to repaint.
---S24: these three callbacks are also the only moments the SEAT MAP itself can
---change, so this is where State.hot_seat is re-derived. Without it the flag was
---fixed at load and at game start (bridge.lua Bridge.refresh_hot_seat, called
---from main.lua's onLoad and Setup.commit_start_game): a second human joining
---mid-game stayed in hot-seat mode until the next reload, and the whole
---per-seat layer below stayed inert for them.
---
---The false -> true transition needs its own arm. Once the flag flips back to
---hot seat this function stops writing, so a colour restriction painted while
---two humans were seated would LATCH -- and the seat it names has just emptied,
---which is precisely the "visible to nobody" freeze the rest of this comment
---describes, arrived at from the other direction. Clear it on the way out.
---Solo play stays byte-identical: neither arm fires when the flag was already
---true, so no visibility attribute is ever written (see _show_hud_prompt).
---
---Both arms cover EVERY restricted panel (UI_Decision.VISIBILITY_PANEL_IDS),
---not just enginePrompt. The card-pick popups are the ones carrying hidden
---information, so getting them wrong is worse than getting enginePrompt wrong:
---  - going online -> hot seat, a popup restricted to the seat that just
---    emptied is readable by nobody, exactly like the prompt;
---  - going hot seat -> online, a popup painted while only one human was
---    seated carries NO restriction at all (see _show_spell_pick_panel et al,
---    which skip the write entirely in hot-seat play), so the human who just
---    sat down can read the other player's hand until the next repaint. That
---    is the Audit Item 6 leak, reached from the mirror direction.
local function _repaint_prompt_visibility()
    local was_online = State.hot_seat == false
    if Bridge and Bridge.refresh_hot_seat then
        pcall(Bridge.refresh_hot_seat)
    end
    local is_online = State.hot_seat == false
    -- S193 F5: a seat emptying (or taken again) shows or hides the Blue
    -- Human/Bot toggle (Red may hand an absent Blue to the bot).
    if UI_Engine and UI_Engine.paint_bot_toggle then
        pcall(UI_Engine.paint_bot_toggle)
    end
    -- Review R-S4: a hot-seat manual-play confirm still open becomes a vote.
    if is_online and not was_online then
        UI_Engine.manual_went_online()
    end
    -- S351: the Decks screen's private parts (a custom wall, its link row) follow the seat map too, and (fix round,
    -- U4) a half whose role changed with the seat map is read again.
    local decks = rawget(_G, "DecksUI")
    if
        type(decks) == "table"
        and decks.repaint
        and (is_online ~= was_online or (decks.roles_changed and decks.roles_changed()))
    then
        pcall(decks.repaint)
    end
    -- S353 fix round: the Deck Analyser's private custom deck follows the seat map the same way.
    local analyser = rawget(_G, "AnalyserUI")
    if is_online ~= was_online and type(analyser) == "table" and analyser.repaint then
        pcall(analyser.repaint)
    end
    -- Review R-S1: the owner's seat emptied (or was taken again) under the
    -- prompt on screen -- re-show it, so it reads "Waiting for ..." with no
    -- buttons, or gets its real text and buttons back. The re-show repaints
    -- the visibility, the cue and the waiting line itself.
    if is_online and _current_prompt_owner and UI_Decision.owner_absent() ~= (UI_Decision._absent_painted == true) then
        UI_Decision._reshow_current()
        return
    end
    if is_online and State.pending_decision then
        _set_all_panel_visibility(_prompt_visibility_color())
        -- The badge reads the SAME seat map as the write above, so it inherits
        -- the TIME-OF-CHECK gap this function exists to close: the owner's seat
        -- emptying between paint and click flips visibility to "" (open to
        -- everyone) while the message painted a moment earlier still says the
        -- prompt is that seat's. Repainting from the same callbacks keeps the
        -- two moving together.
        --
        -- S31: this DOES now re-message, and only here. _paint_seat_cue keys
        -- its one-shot on owner + "was that seat occupied", and this is the
        -- only site that can observe the second half change under a live
        -- prompt -- so a disconnect says "SEAT EMPTY" and a reconnect hands the
        -- question back. It still cannot repeat itself: an unchanged seat map
        -- reproduces the same key. (Before S31 the key was the owner alone and
        -- the callback was silent by construction.)
        _paint_seat_cue()
        -- S193: the waiting line reads the same seat map.
        UI_Decision._paint_waiting()
    elseif was_online and not is_online then
        _set_all_panel_visibility("")
        -- Online -> hot seat: the badge stops being seat-gated at all, so a
        -- prompt whose owner colour had emptied (badge cleared) must get its
        -- badge back -- hot seat is where the cue matters most.
        _paint_seat_cue()
        -- S193: no waiting line in hot seat.
        UI_Decision.clear_waiting()
    end
end

---S193 F5: the same repaint, for onBotSeatToggle (declared above this local).
UI_Decision._repaint_seat_map = _repaint_prompt_visibility

---TTS lifecycle callback: fired when a seated player's colour changes
---(e.g. a hand-off, or a player picking a different seat). See
---_repaint_prompt_visibility's doc comment (Audit Item 4).
function onPlayerChangeColor(_color)
    _repaint_prompt_visibility()
end

---TTS lifecycle callback: fired when a player connects. A newly-connected
---player could be seating at the prompt owner's colour, or freeing up a
---seat that changes who owns it -- either way the visibility may be stale.
---See _repaint_prompt_visibility's doc comment (Audit Item 4).
function onPlayerConnect(_player)
    _repaint_prompt_visibility()
end

---TTS lifecycle callback: fired when a player disconnects -- the exact
---scenario proven by probe (Audit Item 4): the prompt owner's seat empties
---out from under an already-painted, colour-restricted panel, leaving it
---visible to nobody. See _repaint_prompt_visibility's doc comment.
function onPlayerDisconnect(_player)
    _repaint_prompt_visibility()
end

---Show the decision dialog for the given decision data.
---
---Audit Item 1: an unrecognized d.type used to fall through this dispatch
---silently -- no branch matched, nothing rendered, no error. Since
---State.set_pending_decision assigns State.pending_decision BEFORE firing
---this function (see state.lua), the decision-queue drain's loop condition
---(pending_decision == nil) read that as "a prompt is on screen" and never
---promoted anything else -- ONE unrecognized type parked the WHOLE queue
---behind an invisible prompt. This now warns loudly and returns `false` so
---a caller driving the decision queue (main.lua's State._on_pending_decision
---hook) can treat it as a refusal: clear the decision and let the drain
---continue to the next queued entry instead of stranding it.
---
---Audit Item 5: the owner (_current_prompt_owner) is looked up FIRST (via
---`handler`) but only ASSIGNED once a matching handler is confirmed to
---exist, immediately before that handler runs (which will synchronously
---reach _show_hud_prompt). A type with no handler therefore changes
---NEITHER the owner nor the visibility it drives -- previously the owner
---was reassigned unconditionally in this function's prologue regardless of
---whether anything could render, silently stealing the click-gate owner out
---from under whatever prompt was still actually on screen.
---@param d table Decision data from State.set_pending_decision
---@return boolean rendered `true` if a matching handler ran, `false` if the
---  type is unrecognized and nothing was rendered.
function UI_Decision.show(d)
    local handler
    if d.type == "setup_ready" then
        handler = UI_Decision._show_setup_ready
    elseif d.type == "agent_plan" then
        handler = UI_Decision._show_agent_plan
    elseif d.type == "mulligan" then
        handler = UI_Decision._show_mulligan
    elseif d.type == "setup_bid" then
        handler = UI_Decision._show_setup_bid
    elseif d.type == "setup_bid_choice" then
        handler = UI_Decision._show_setup_bid_choice
    elseif d.type == "setup_bid_tiebreak_roll" then
        handler = UI_Decision._show_setup_bid_tiebreak_roll
    elseif d.type == "die_roll" then
        handler = UI_Decision._show_die_roll
    elseif d.type == "deployment_zone_choice" then
        handler = UI_Decision._show_deployment_zone_choice
    elseif d.type == "initiative_bid_challenger" then
        handler = UI_Decision._show_initiative_bid_challenger
    elseif d.type == "initiative_bid_holder" then
        handler = UI_Decision._show_initiative_bid_holder
    elseif d.type == "deploy_order" then
        handler = UI_Decision._show_deploy_order
    elseif d.type == "action_first_activator" then
        handler = UI_Decision._show_action_first_activator
    elseif d.type == "deploy_select" then
        handler = UI_Decision._show_deploy_select
    elseif d.type == "deploy_place" then
        handler = UI_Decision._show_deploy_place
    elseif d.type == "deploy_equip_select" then
        handler = UI_Decision._show_deploy_equip_select
    elseif d.type == "deploy_equip_target" then
        handler = UI_Decision._show_deploy_equip_target
    elseif d.type == "deploy_swap_source" then
        handler = UI_Decision._show_deploy_swap_source
    elseif d.type == "deploy_swap_target" then
        handler = UI_Decision._show_deploy_swap_target
    elseif d.type == "action_select_unit" then
        handler = UI_Decision._show_action_select_unit
    elseif d.type == "action_choose_action" then
        handler = UI_Decision._show_action_choose_action
    elseif d.type == "action_select_spell_target" then
        handler = UI_Decision._show_action_select_spell_target
    elseif d.type == "action_select_skill_target" then
        handler = UI_Decision._show_action_select_skill_target
    elseif d.type == "action_select_skill_position" then
        handler = UI_Decision._show_action_select_skill_position
    elseif d.type == "action_select_skill_discard_spell" then
        handler = UI_Decision._show_action_select_skill_discard_spell
    elseif d.type == "action_select_skill_reforge_item" then
        handler = UI_Decision._show_action_select_skill_reforge_item
    elseif d.type == "action_select_skill_reforge_target" then
        handler = UI_Decision._show_action_select_skill_reforge_target
    elseif d.type == "action_select_skill_necromancy" then
        handler = UI_Decision._show_action_select_skill_necromancy
    elseif d.type == "action_select_skill_call_spellbound" then
        handler = UI_Decision._show_action_select_skill_call_spellbound
    elseif d.type == "action_select_skill_call_spellbound_mode" then
        handler = UI_Decision._show_action_select_skill_call_spellbound_mode
    elseif d.type == "action_charge_pick_target" then
        handler = UI_Decision._show_action_charge_pick_target
    elseif d.type == "action_granted_charge_pick" then
        handler = UI_Decision._show_action_granted_charge_pick
    elseif d.type == "end_phase_claim_order" then
        handler = UI_Decision._show_end_phase_claim_order
    elseif d.type == "concurrent_trigger_side" then
        handler = UI_Decision._show_concurrent_trigger_side
    elseif d.type == "concurrent_trigger_order" then
        handler = UI_Decision._show_concurrent_trigger_order
    elseif d.type == "defeat_effect_order" then
        handler = UI_Decision._show_defeat_effect_order
    elseif d.type == "relic_claim" then
        handler = UI_Decision._show_relic_claim
    elseif d.type == "action_use_fang" then
        handler = UI_Decision._show_action_use_fang
    elseif d.type == "action_use_spelleater" then
        handler = UI_Decision._show_action_use_spelleater
    elseif d.type == "everkeep_reliquary" then
        handler = UI_Decision._show_action_everkeep_reliquary
    elseif d.type == "damage_absorb" then
        handler = UI_Decision._show_damage_absorb
    elseif d.type == "pull_decision" then
        handler = UI_Decision._show_pull_decision
    elseif d.type == "swift_reaction" then
        handler = UI_Decision._show_swift_reaction
    elseif d.type == "proactive_swift_window" then
        handler = UI_Decision._show_proactive_swift_window
    elseif d.type == "knockback_decision" then
        handler = UI_Decision._show_knockback_decision
    elseif d.type == "distract" then
        handler = UI_Decision._show_distract
    elseif d.type == "persist" then
        handler = UI_Decision._show_persist
    elseif d.type == "hammerhafts_heritage_draw" then
        handler = UI_Decision._show_hammerhafts_heritage_draw
    elseif d.type == "overwatch" then
        handler = UI_Decision._show_overwatch
    elseif d.type == "retaliation_offer" then
        handler = UI_Decision._show_retaliation_offer
    elseif d.type == "spell_immunity" then
        handler = UI_Decision._show_spell_immunity
    elseif d.type == "deaths_whisper" then
        handler = UI_Decision._show_deaths_whisper
    elseif d.type == "call_the_fallen" then
        handler = UI_Decision._show_call_the_fallen
    elseif d.type == "liastrum_transmuter" then
        handler = UI_Decision._show_liastrum_transmuter
    elseif d.type == "relentless_surge" then
        handler = UI_Decision._show_relentless_surge
    elseif d.type == "echo_of_sarstan" then
        handler = UI_Decision._show_echo_of_sarstan
    elseif d.type == "runefold_pick" then
        handler = UI_Decision._show_runefold_pick
    elseif d.type == "last_wail" then
        handler = UI_Decision._show_last_wail
    elseif d.type == "jinx_discard" then
        handler = UI_Decision._show_jinx_discard
    -- S24 Stage 8: the orphan legacy reactions. Every one of these types
    -- reached this chain and matched NOTHING, so it fell through to the
    -- "no UI handler" arm below -- printed a refusal, returned false, and
    -- main.lua refused the decision. The reactions were lost, not hung.
    -- entrap_the_mind is absent on purpose (the engine sweep deleted the
    -- type and routed it onto action_granted_ap_choose); soul_tethering is
    -- three types because the composite decision was split into three
    -- chained steps. See the handler block for both.
    elseif d.type == "andravons_protection" then
        handler = UI_Decision._show_andravons_protection
    elseif d.type == "calderas_fist" then
        handler = UI_Decision._show_calderas_fist
    elseif d.type == "divine_retribution" then
        handler = UI_Decision._show_divine_retribution
    elseif d.type == "dreadful_command" then
        handler = UI_Decision._show_dreadful_command
    -- S72 (RP-11 / D-9): Essence Burst's enemy pick, when two or more enemies
    -- are engaged with the allies a spell healed.
    elseif d.type == "essence_burst" then
        handler = UI_Decision._show_essence_burst
    -- S72 (RP-11): Soul Sacrifice's cast-cost choice -- the active Griza takes
    -- the spell's cost as damage, or the echo is paid.
    elseif d.type == "soul_sacrifice" then
        handler = UI_Decision._show_soul_sacrifice
    -- S77: Catalyst's offer -- exhaust a Liastrum Accumulator to reduce the
    -- cast's cost by 2 (Spells.pay_cast_cost stage 1).
    elseif d.type == "catalyst" then
        handler = UI_Decision._show_catalyst
    -- S204: the generic "you may discard a card" (Syphon, Harvest), raised in
    -- the same stage after the Catalyst offers.
    elseif d.type == "optional_discard" then
        handler = UI_Decision._show_optional_discard
    -- S73 (RP-11): Mystic Reverberation's unit pick -- repeat a resolved
    -- spell's effect on another unit within 6" of the exhausted Kar-Mamok.
    elseif d.type == "mystic_reverberation" then
        handler = UI_Decision._show_mystic_reverberation
    -- S74 (register D-2): Necrophage's pick -- banish a unit card from any
    -- discard pile; the Barrow Defiler copies its skills for this activation.
    elseif d.type == "necrophage" then
        handler = UI_Decision._show_necrophage
    -- S76: Penance's amount pick -- the bearer may take up to 2 damage before
    -- its attack die; the attack deals that much extra.
    elseif d.type == "penance" then
        handler = UI_Decision._show_penance
    -- S77 (D-3 batch 3): Sentinel's Yes / No, Unleash's target pick, Command
    -- Beast's Beast pick.
    elseif d.type == "sentinel" then
        handler = UI_Decision._show_sentinel
    elseif d.type == "unleash" then
        handler = UI_Decision._show_unleash
    elseif d.type == "command_beast" then
        handler = UI_Decision._show_command_beast
    -- S77 (D-3 batch 3): Convoke Fallen's pick -- the defeated Mashr's owner may
    -- play a Fallen unit of its rank or lower from the deck in its place.
    elseif d.type == "convoke_fallen" then
        handler = UI_Decision._show_convoke_fallen
    -- S78 (D-3 batch 4, lua/effects/pack_spells_b.lua): the mid-resolution
    -- prompts of Salvage, Demand Confession, Triumvirate Liturgy and Choice
    -- of Malady.
    elseif d.type == "salvage_pick" then
        handler = UI_Decision._show_salvage_pick
    elseif d.type == "demand_confession_reveal" then
        handler = UI_Decision._show_demand_confession_reveal
    elseif d.type == "demand_confession_answer" then
        handler = UI_Decision._show_demand_confession_answer
    elseif d.type == "enforce_balance_discard" then
        handler = UI_Decision._show_enforce_balance_discard
    elseif d.type == "demand_confession_discard" then
        handler = UI_Decision._show_demand_confession_discard
    elseif d.type == "triumvirate_refresh" then
        handler = UI_Decision._show_triumvirate_refresh
    elseif d.type == "choice_of_malady" then
        handler = UI_Decision._show_choice_of_malady
    -- S29: the two non-unit slot kinds of the multi-slot answer protocol. A
    -- unit slot needs no branch -- it reuses action_select_spell_target
    -- verbatim. Without these two the engine raises a decision that
    -- UI_Decision.show cannot match, which does not hang: it prints a refusal,
    -- returns false, and main.lua refuses the decision. The prompt is LOST,
    -- and the cast silently unwinds -- the exact S24 Stage 8 failure.
    elseif d.type == "action_select_spell_slot_mode" then
        handler = UI_Decision._show_spell_slot_mode
    elseif d.type == "action_select_spell_slot_item" then
        handler = UI_Decision._show_spell_slot_item
    -- S31: the fourth slot kind. Same stakes as the two above -- without this
    -- arm the walk raises a decision nothing matches, `show` prints its refusal
    -- and returns false, main.lua refuses the decision, and the cast unwinds
    -- with no prompt on screen and nothing said about why.
    elseif d.type == "action_select_spell_slot_card_name" then
        handler = UI_Decision._show_spell_slot_card_name
    -- S34: the fifth slot kind. A position slot's answer arrives from a
    -- standee drag (main.lua's drop door, mode "spell_pick_position"), not
    -- from any panel -- but the raise still needs this arm, or `show` prints
    -- its refusal, main.lua refuses the decision, and the cast unwinds with
    -- nothing on screen and nothing said about why.
    elseif d.type == "action_select_spell_slot_position" then
        handler = UI_Decision._show_spell_slot_position
    -- S34 Stage G: the number slot -- one button per legal amount on the
    -- shared card-pick panel, exactly the mode/item/card_name shape. Same
    -- stakes as its siblings: without this arm the walk raises a decision
    -- nothing matches, `show` prints its refusal and returns false, main.lua
    -- refuses the decision, and the cast unwinds with nothing on screen.
    -- (The `roll` slot kind needs no arm of its own -- it raises the
    -- EXISTING die_roll type, rendered above.)
    elseif d.type == "action_select_spell_slot_number" then
        handler = UI_Decision._show_spell_slot_number
    elseif d.type == "warding_insight" then
        handler = UI_Decision._show_warding_insight
    elseif d.type == "molechs_augury" then
        handler = UI_Decision._show_molechs_augury
    elseif d.type == "chaotic_impulse" then
        handler = UI_Decision._show_chaotic_impulse
    -- S135: Ark's Vision's "you may reveal one of them" (effects/legacies.lua).
    elseif d.type == "arks_vision" then
        handler = UI_Decision._show_arks_vision
    -- S200: the generic labelled-button choice (Stance; effects/templates.lua
    -- Templates.ability_choice).
    elseif d.type == "ability_choice" then
        handler = UI_Decision._show_ability_choice
    elseif d.type == "soul_tethering" then
        handler = UI_Decision._show_soul_tethering
    elseif d.type == "soul_tethering_ally" then
        handler = UI_Decision._show_soul_tethering_ally
    elseif d.type == "soul_tethering_skill" then
        handler = UI_Decision._show_soul_tethering_skill
    elseif d.type == "cleave_attack" then
        handler = UI_Decision._show_cleave_attack
    elseif d.type == "action_granted_attack_target" then
        handler = UI_Decision._show_action_granted_attack_target
    elseif d.type == "action_granted_move" then
        handler = UI_Decision._show_action_granted_move
    elseif d.type == "action_granted_ap_choose" then
        handler = UI_Decision._show_action_granted_ap_choose
    elseif d.type == "action_granted_ap_skill_target" then
        handler = UI_Decision._show_action_granted_ap_skill_target
    elseif d.type == "action_granted_choose" then
        handler = UI_Decision._show_action_granted_choose
    end

    if not handler then
        if printToAll then
            printToAll(
                "[no UI handler for decision type " .. tostring(d.type) .. "] -- refusing this prompt.",
                { r = 1, g = 0.3, b = 0.3 }
            )
        end
        return false
    end

    -- end_phase_claim_order, die_roll, and setup_bid_tiebreak_roll stay
    -- globally visible regardless of d.player_key: all three are "watch the
    -- physical d20 / negotiate together" spectacles both players need to
    -- see. Every other decision type is owned by d.player_key (nil when the
    -- decision genuinely has no single owner).
    --
    -- S193 (6.12): ONLINE they are owned by their seat like every other prompt
    -- (the roller; the initiative seat for the claim order). Two people at two
    -- screens see the physical d20 on the table anyway; what they must not get
    -- is the other seat's prompt text on their own banner with no button
    -- ("TERRAIN ORDER: Blue: roll your d20" on Red). The other seat gets the
    -- waiting line instead (UI_Decision._paint_waiting). Hot seat keeps them
    -- owner-less: one human answers both seats there.
    local roll_like = d.type == "end_phase_claim_order" or d.type == "die_roll" or d.type == "setup_bid_tiebreak_roll"
    if roll_like and State.hot_seat == false then
        local seat = d.player_key
        if d.type == "setup_bid_tiebreak_roll" and d.context and d.context.roll_for then
            seat = d.context.roll_for
        end
        _current_prompt_owner = seat
    elseif roll_like then
        _current_prompt_owner = nil
        -- S50: an owner-less prompt that still carries a player_key DOES move
        -- the hot-seat human (main.lua's decision hook switches seats on any
        -- player_key -- die_roll always had one, end_phase_claim_order has had
        -- one since S50 CA-12). When it names a different seat from the one the
        -- toast last announced, the seat left, so re-arm the dedupe: the next
        -- owned prompt for the old seat is a real hand-off back. Same seat
        -- (P1 -> die_roll(P1) -> P1) stays silent, as before.
        if d.player_key and _seat_toast_owner and _seat_toast_owner:match("^[^|]+") ~= d.player_key then
            _seat_toast_owner = nil
        end
    else
        _current_prompt_owner = d.player_key
    end
    handler(d)
    -- S81 (BOT-l): after the handler, so whatever it painted is overpainted.
    if d.player_key and State.is_bot and State.is_bot(d.player_key) then
        UI.setAttribute("enginePromptText", "text", UI_Decision.bot_thinking_text(d.player_key))
        UI.setAttribute("enginePrompt", "active", "true")
        UI_Decision.hide_bot_pickers()
    elseif UI_Decision.owner_absent() then
        -- Review R-S1: after the handler too, so whatever pickers or buttons
        -- it painted after _show_hud_prompt are taken down, and the world
        -- target buttons go (a re-show redraws them when the seat returns).
        UI.setAttribute("enginePromptText", "text", UI_Decision.absent_text(_current_prompt_owner))
        UI.setAttribute("enginePrompt", "active", "true")
        UI_Decision.hide_bot_pickers()
        UI_Decision._absent_painted = true
        if Bridge and Bridge.clear_unit_buttons then
            pcall(Bridge.clear_unit_buttons)
        end
    end
    -- S193 (2.3): a turn-owner prompt moves the turn strip to its seat
    -- (UI_Engine.turn_strip_seat), so the HUD repaints here -- the deploy-order
    -- and first-activator choices used to leave "P1 Turn" up while Blue held
    -- them. Reaction prompts never reach this (TURN_OWNER_TYPES).
    if UI_Engine.TURN_OWNER_TYPES[d.type] and UI_Engine.update then
        pcall(UI_Engine.update)
    end
    return true
end

-- Module-local state for two-step relic claim flow
local _relic_claim_sub_step = nil -- nil (unit selection) or "source" (relic source)
local _relic_claim_selection = nil -- {unit_id, husk_id} from step 1

---Get the current relic claim sub-step (for click handlers in main.lua).
---@return string|nil
function UI_Decision.get_relic_claim_sub_step()
    return _relic_claim_sub_step
end

---Get the stored relic claim selection (for click handlers in main.lua).
---@return table|nil {unit_id, husk_id}
function UI_Decision.get_relic_claim_selection()
    return _relic_claim_selection
end

---Store a relic claim unit/husk selection and transition to source sub-step.
---@param unit_id string
---@param husk_id string
---@param d table Decision data
function UI_Decision.set_relic_claim_selection(unit_id, husk_id, d)
    _relic_claim_selection = { unit_id = unit_id, husk_id = husk_id }
    UI_Decision._show_relic_source_prompt(d)
end

-- Swift-reaction / generic card-pick slot state. Declared here (ahead of
-- _hide_reactive_popups) rather than down in the "Swift-reaction picker
-- popup" section below, so _hide_reactive_popups can clear the slot maps
-- directly instead of only hiding the XML panel (review fix, Task B3 piece
-- 2/5: a stale _swift_reaction_slots entry could otherwise resolve a click
-- against a panel that is no longer visible — today unreachable through a
-- real player click since the inactive panel isn't interactable, but that
-- makes the click gate's correctness rest on TTS panel visibility instead
-- of engine state, which is fragile). _swift_reaction_slots holds the
-- DISPLAYED label per slot (used by the plain swift_reaction path);
-- _card_pick_values holds the RESOLVED value per slot for
-- _show_card_pick_panel callers, kept separate so a decorative .label
-- can never leak into the decision's card_name (Task B3 piece 1 review
-- fix).
local _swift_reaction_slots = {}
local _card_pick_values = {}

-- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 2): pagination
-- state for _show_card_pick_panel when the caller's entry list exceeds the
-- panel's SWIFT_REACTION_MAX_SLOTS (declared further down the file) real
-- buttons. Config.STARTING_HAND_SIZE is 7 and NO hand-size limit exists
-- anywhere in the engine, so a caller offering "any card in hand" (e.g.
-- Relentless Surge, ui.lua:_show_relentless_surge) can legitimately have
-- more entries than the panel has slots on the very first activation of
-- the game -- before this fix, entries past the 6th were simply
-- unreachable (truncated with only a chat-log warning), an unofferable
-- legal choice. Reusing the SAME 6 physical buttons (no new XML/picker,
-- per G4) rather than growing the panel: the last slot becomes a "More"
-- control that cycles pages (wrapping back to page 1) instead of resolving,
-- so every entry is reachable, just not all on one screen.
-- _card_pick_state is nil when the current render fits in one page (every
-- pre-existing caller with <= 6 entries; behavior there is byte-identical
-- to before this fix). {title, labels, values, page} when paginated --
-- labels/values are the FULL, already-resolved (label, value) pairs across
-- every valid entry, sliced into pages by _render_card_pick_page.
-- _CARD_PICK_MORE is a table (not a string) precisely so it can never
-- collide with a real card_name value threaded through _card_pick_values.
local _card_pick_state = nil
local _CARD_PICK_MORE = {}

---Hide the swift-reaction and knockback popups (plus the knockback
---per-slot buttons). Shared by UI_Decision.hide() and _show_hud_prompt's
---default-hide list (Task B3 piece 2) so the two can never drift apart —
---previously only hide() hid these two, so any flow that raised a NEW HUD
---prompt without routing through hide() (e.g. a decision-queue drain) left
---a stale swift-reaction or knockback popup floating over it. Declared
---here (before both call sites) using literal ids rather than the
---SWIFT_REACTION_MAX_SLOTS / KNOCKBACK_MAX_INCHES module-locals declared
---further down the file, so it has no forward-reference ordering issue.
---Also clears the swift-reaction slot maps (review fix) so they can never
---outlive the visible panel.
local function _hide_reactive_popups()
    _swift_reaction_slots = {}
    _card_pick_values = {}
    _card_pick_state = nil
    UI.setAttribute("engineSwiftReaction", "active", "false")
    -- Audit Item 6: engineSwiftReaction can list the responder's hand
    -- cards (a swift-reaction or generic card-pick decision) -- clear its
    -- per-player visibility alongside the panel every time it's hidden.
    -- UNCONDITIONAL, for the reason spelled out on
    -- UI_Decision.VISIBILITY_PANEL_IDS: gating this on the same
    -- State.hot_seat == false as the write makes it a one-way latch that
    -- can strand a restriction on a seat nobody occupies. Writing "" when
    -- hot-seat play never wrote anything is a no-op.
    UI.setAttribute("engineSwiftReaction", "visibility", "")
    UI.setAttribute("engineKnockback", "active", "false")
    UI.setAttribute("engineKnockbackBtn0", "active", "false")
    UI.setAttribute("engineKnockbackBtn1", "active", "false")
    UI.setAttribute("engineKnockbackBtn2", "active", "false")
    UI.setAttribute("engineKnockbackBtn3", "active", "false")
    UI.setAttribute("engineKnockbackBtn4", "active", "false")
    UI.setAttribute("engineKnockbackBtn5", "active", "false")
end

---Hide the prompt area. Reset relic claim sub-step. Also hides the
---discard-pick, spell-pick, swift-reaction, and knockback popups so they
---don't linger after the player resolves the picker (each popup is owned
---by the same decision type that surfaces it).
function UI_Decision.hide()
    UI.setAttribute("enginePrompt", "active", "false")
    -- Task B4 / Audit Item 3: reset a targeted prompt's visibility back to
    -- "everyone" before the panel goes inactive, so it can never come back
    -- up stuck invisible for the NEXT, untargeted prompt.
    --
    -- This reset is UNCONDITIONAL -- it used to be guarded by the SAME
    -- condition as the write (State.hot_seat == false), which made it a
    -- one-way latch: paint under hot_seat == false writes e.g. "Red", and
    -- if hot_seat later flips back to true (State.init() does this
    -- unconditionally on every onLoad, and the runtime XmlUI attribute
    -- survives a Global-script re-push) nothing ever clears it again --
    -- every future prompt stays invisible to the other player forever.
    -- Writing "" when hot-seat play never set anything in the first place
    -- is a harmless no-op, so there is no byte-identical requirement to
    -- preserve here. A5: _show_hud_prompt's own write now carries the same
    -- unconditional clear in an `else` -- hide() alone was not enough, since
    -- a decision-queue drain re-shows the prompt without ever calling it.
    UI.setAttribute("enginePrompt", "visibility", "")
    UI.setAttribute("engineDiscardPick", "active", "false")
    UI.setAttribute("engineSpellPick", "active", "false")
    -- Audit Item 6: engineSpellPick / engineDiscardPick can carry hidden
    -- information (a player's own hand / discard), so their visibility
    -- must be cleared alongside the panel every time it's hidden here too
    -- -- not just from their own _hide_*_panel helpers (which this
    -- function bypasses by writing "active" directly, above).
    -- UNCONDITIONAL, same latch argument as enginePrompt's clear above.
    UI.setAttribute("engineSpellPick", "visibility", "")
    UI.setAttribute("engineDiscardPick", "visibility", "")
    -- S193 (O6): the three action panels joined the restricted list, so their
    -- clear is here too (UNCONDITIONAL, the same latch argument). Their
    -- `active` is left alone on purpose -- see UI_Decision.reset_action_panels.
    --
    -- Review R-H3: ONLINE the clear is skipped. Because `active` is left alone,
    -- clearing the restriction here opened the owner's skills / relics /
    -- legacies to every colour (spectators too) for the gap between this
    -- resolve and the next prompt's paint. The latch argument is still met
    -- without it: _show_hud_prompt writes these three on every paint (with an
    -- unconditional "" in hot seat), _repaint_prompt_visibility clears them on
    -- the online -> hot-seat flip, and main.lua's onLoad resets them.
    if State.hot_seat ~= false then
        UI.setAttribute("engineSkills", "visibility", "")
        UI.setAttribute("engineActiveRelics", "visibility", "")
        UI.setAttribute("engineLegacies", "visibility", "")
    end
    -- S25 Stage C: the seat badge goes with the panel. UNCONDITIONAL, same
    -- latch argument as the visibility clears above -- a badge left naming the
    -- seat of a prompt that is no longer on screen is worse than a stale
    -- visibility, because it is affirmatively wrong rather than merely
    -- invisible. Routed through the shared clear (NOT _paint_seat_cue, which
    -- also owns the toast and must not re-arm it here -- hide() runs on every
    -- single resolve, so re-arming would reinstate a toast per prompt).
    UI_Decision.clear_seat_badge()
    _hide_reactive_popups()
    _relic_claim_sub_step = nil
    _relic_claim_selection = nil
    _current_prompt_owner = nil
    UI_Decision._absent_painted = false
end

---Resolve the current decision: hide prompt, forward choice to State.
---@param choice any The player's choice
function UI_Decision.resolve(choice)
    UI_Decision.hide()
    if Bridge then
        Bridge.highlight_bid_zone("player1", false)
        Bridge.highlight_bid_zone("player2", false)
        Bridge.clear_unit_buttons()
    end
    State.resolve_decision(choice)
end

-- ============================================================
-- Shared helpers
-- ============================================================

---S248: the least width (px) a prompt button needs to show `label` whole at
---its 14 px bold font: 7.5 px a character plus the button's own margins,
---never over 160. 0 for no label. Measured: "Start the Game" fits 120.
---@param label string|nil
---@return integer
function UI_Decision.prompt_button_min_width(label)
    if type(label) ~= "string" or label == "" then
        return 0
    end
    return math.min(160, math.ceil(7.5 * #label) + 18)
end

local function _show_hud_prompt(text, btn1_label, btn2_label)
    -- S81 (BOT-l): a bot seat's prompt shows who is deciding, and no buttons.
    local absent = false
    if UI_Decision.bot_owns_prompt() then
        text = UI_Decision.bot_thinking_text(UI_Decision.prompt_seat())
        btn1_label, btn2_label = nil, nil
    elseif UI_Decision.owner_absent() then
        -- Review R-S1: an absent seat's prompt names who is awaited, no buttons.
        absent = true
        text = UI_Decision.absent_text(_current_prompt_owner)
        btn1_label, btn2_label = nil, nil
    end
    UI_Decision._absent_painted = absent
    UI.setAttribute("enginePromptText", "text", text)
    UI.setAttribute("enginePromptBtn1", "active", btn1_label and "true" or "false")
    if btn1_label then
        UI.setAttribute("enginePromptBtn1", "text", btn1_label)
    end
    UI.setAttribute("enginePromptBtn2", "active", btn2_label and "true" or "false")
    if btn2_label then
        UI.setAttribute("enginePromptBtn2", "text", btn2_label)
    end
    -- Mode toggles are only relevant during action_choose_action and the
    -- granted AP prompt (S151: Charge (n) / Shift); hide them by default.
    -- _show_action_choose_action and _show_action_granted_ap_choose re-enable
    -- them explicitly.
    UI.setAttribute("enginePromptModeCharge", "active", "false")
    UI.setAttribute("enginePromptModeShift", "active", "false")
    -- S151: the granted prompt widens the toggles and narrows btn1; every
    -- prompt starts from the XML layout again (the action menu's toggles keep
    -- their old squeeze, unchanged).
    UI.setAttribute("enginePromptModeCharge", "minWidth", "0")
    UI.setAttribute("enginePromptModeCharge", "preferredWidth", "80")
    UI.setAttribute("enginePromptModeShift", "minWidth", "0")
    UI.setAttribute("enginePromptBtn1", "preferredWidth", "140")
    -- S248: a floor from the label's length. A long prompt text squeezed the
    -- buttons below their labels ("Confirm Placement", "Done Equipping",
    -- "Start the Game": cut on both sides on TTS v20.0.6).
    UI.setAttribute("enginePromptBtn1", "minWidth", tostring(UI_Decision.prompt_button_min_width(btn1_label)))
    UI.setAttribute("enginePromptBtn2", "minWidth", tostring(UI_Decision.prompt_button_min_width(btn2_label)))
    UI.setAttribute("enginePrompt", "active", "true")
    -- Task B4: per-player visibility. A RESTRICTION (a seat colour) is only
    -- ever painted in online play (State.hot_seat == false) -- in hot-seat
    -- play switch_seat_for_player already relocates the single human, so a
    -- colour there could only hide the panel from somebody.
    --
    -- A5: but the write has an unconditional `else` clearing it, because a
    -- write with no clear beside it is the same one-way latch the CLEARS in
    -- UI_Decision.hide() / _repaint_prompt_visibility were fixed for. hide()
    -- is not enough on its own: a decision-queue drain promotes the next
    -- entry straight over the live prompt via UI_Decision.show and never
    -- calls hide() (which is why the default-hide pass below exists at all).
    -- So paint "Red" online -> the flag flips back to true (State.init()
    -- re-forces it on every onLoad, and the runtime XmlUI attribute survives
    -- a Global re-push) -> the next prompt re-shows still restricted to a
    -- seat nobody occupies, which is visible to NOBODY: a silent freeze.
    -- Writing "" where hot-seat play previously wrote nothing is the XmlUI
    -- default ("visible to everyone") and so a behavioural no-op -- the same
    -- argument this function's engineSpellPick/engineDiscardPick clears and
    -- UI_Decision.hide()'s enginePrompt clear already make. See
    -- UI_Decision.VISIBILITY_PANEL_IDS.
    --
    -- S193 (O6): the three action-HUD panels (the active unit's skills, relics
    -- and legacy abilities) carry the SAME restriction: they belong to the
    -- action menu's owner, and the other seat saw and could click them. They
    -- are default-hidden below and re-shown by _show_action_choose_action
    -- after this call, so writing their visibility here covers every show.
    local prompt_visibility = ""
    if State.hot_seat == false then
        prompt_visibility = _prompt_visibility_color()
    end
    UI.setAttribute("enginePrompt", "visibility", prompt_visibility)
    UI.setAttribute("engineSkills", "visibility", prompt_visibility)
    UI.setAttribute("engineActiveRelics", "visibility", prompt_visibility)
    UI.setAttribute("engineLegacies", "visibility", prompt_visibility)
    -- S25 Stage C: the seat badge + hand-off toast. One call here covers every
    -- prompt in the file, including the seven sites that never reach
    -- UI_Decision.show. See _paint_seat_cue for why it is an element rather
    -- than a text prefix, and why the toast is not left to
    -- Bridge.switch_seat_for_player's chat line. UNLIKE the visibility write
    -- above it is not gated on State.hot_seat: hot-seat play is where the
    -- invisible hand-off actually happened, and online play is where
    -- switch_seat_for_player prints nothing at all -- both need it.
    _paint_seat_cue()
    -- S193 (2.2): the other seat's waiting line, after the cue (whose clear
    -- branch also clears this line).
    UI_Decision._paint_waiting()
    -- Default: hide the unit-skills panel. Decision handlers that want it
    -- visible (action_choose_action when skills are usable) re-enable it
    -- via UI_Decision._show_skill_panel.
    UI.setAttribute("engineSkills", "active", "false")
    -- Same for the active-relics panel and the spell-pick / discard-pick
    -- popups — only specific decision handlers re-surface them. Keeping
    -- engineDiscardPick in the default-hide list ensures the picker is
    -- dismissed automatically when a recall sub-flow advances to a target
    -- picker (HUD switches to action_select_spell_target).
    UI.setAttribute("engineActiveRelics", "active", "false")
    -- S28 Stage E: the legacy panel joins the default-hide pass for the same
    -- reason engineSkills / engineActiveRelics are here — only
    -- _show_action_choose_action re-surfaces it, and a decision-queue drain
    -- promotes the next prompt without ever calling UI_Decision.hide().
    UI.setAttribute("engineLegacies", "active", "false")
    UI.setAttribute("engineSpellPick", "active", "false")
    UI.setAttribute("engineDiscardPick", "active", "false")
    -- Audit Item 6: these two can carry hidden information (a player's own
    -- hand / discard), so their per-player visibility must be cleared
    -- every time a NEW prompt shows too -- not just when they're
    -- explicitly hidden via their own _hide_*_panel helpers (below), which
    -- this default-hide pass bypasses by writing "active" directly, above.
    -- Without this, a flow that raises a new prompt without resolving the
    -- prior spell-pick/discard-pick decision first (e.g. a decision-queue
    -- drain) leaves the outgoing owner's visibility restriction stuck on
    -- whatever panel happens to reuse these ids next.
    -- UNCONDITIONAL (unlike the enginePrompt WRITE above): a clear gated on
    -- State.hot_seat == false stops firing the moment the flag flips back
    -- to true, latching whatever colour was last painted. See
    -- UI_Decision.VISIBILITY_PANEL_IDS.
    UI.setAttribute("engineSpellPick", "visibility", "")
    UI.setAttribute("engineDiscardPick", "visibility", "")
    -- Task B3 piece 2: swift-reaction and knockback previously were only
    -- hidden by UI_Decision.hide() (called on RESOLVE), not here (called on
    -- every new SHOW). A flow that raises a new prompt without resolving
    -- the prior one first — e.g. a decision-queue drain promoting the next
    -- queued entry straight over a still-active swift-reaction/knockback
    -- popup — left the stale popup floating over the new prompt.
    _hide_reactive_popups()
end

-- Slot index → skill_name mapping for the engineSkills HUD panel. Set
-- when the panel is populated; read by onSkillBtnNClick to know which
-- skill the click corresponds to.
---@type table<integer, string>
local _skill_slots = {}
-- Cap on AP-skills the panel can render. Sized for headroom over any
-- realistic seeker design (current shipped seekers have ≤2). To raise
-- this further: bump the constant AND add the matching engineSkillBtnN
-- XML element above + onSkillBtnNClick handler below + .luacheckrc
-- whitelist entry.
local SKILL_PANEL_MAX_SLOTS = 6
-- Skills panel is collapsed by default each time the action prompt
-- re-shows. The user expands it explicitly via the toggle button so
-- the action HUD stays compact during planning. Reset to false on
-- every _show_skill_panel call.
local _skill_panel_expanded = false

-- Panel width steps. Collapsed shows only the toggle (button-sized);
-- expanded grows by one button-step per populated skill slot.
local SKILL_PANEL_COLLAPSED_WIDTH = 160
local SKILL_PANEL_WIDTH_PER_SKILL = 148

---Apply current visibility (toggle text + skill button active flags)
---based on _skill_panel_expanded and the registered slot count.
local function _render_skill_panel()
    local count = 0
    for i = 1, SKILL_PANEL_MAX_SLOTS do
        if _skill_slots[i] then
            count = count + 1
        end
    end
    if count == 0 then
        UI.setAttribute("engineSkills", "active", "false")
        return
    end
    local arrow = _skill_panel_expanded and "▼" or "▶"
    UI.setAttribute("engineSkillsToggle", "text", "Skills (" .. count .. ") " .. arrow)
    for i = 1, SKILL_PANEL_MAX_SLOTS do
        local id = "engineSkillBtn" .. i
        local active = _skill_panel_expanded and _skill_slots[i] ~= nil
        UI.setAttribute(id, "active", active and "true" or "false")
    end
    local width = SKILL_PANEL_COLLAPSED_WIDTH
    if _skill_panel_expanded then
        width = width + SKILL_PANEL_WIDTH_PER_SKILL * count
    end
    UI.setAttribute("engineSkills", "width", tostring(width))
    UI.setAttribute("engineSkills", "active", "true")
end

---Populate and show the unit-skills HUD panel. Always collapsed when
---first shown — the player must click the toggle to reveal the per-
---skill buttons. Pass an empty list to hide the panel entirely.
---@param skills table[] Array of {skill_name, ap_cost, level}
function UI_Decision._show_skill_panel(skills)
    skills = skills or {}
    _skill_slots = {}
    _skill_panel_expanded = false
    if #skills == 0 then
        UI.setAttribute("engineSkills", "active", "false")
        return
    end
    for i = 1, SKILL_PANEL_MAX_SLOTS do
        local entry = skills[i]
        if entry then
            _skill_slots[i] = entry.skill_name
            UI.setAttribute("engineSkillBtn" .. i, "text", entry.skill_name .. " (" .. entry.ap_cost .. " AP)")
        end
    end
    _render_skill_panel()
end

---Toggle between collapsed and expanded states. No-op when no skills
---are registered (panel is hidden).
function UI_Decision._toggle_skill_panel()
    if next(_skill_slots) == nil then
        return
    end
    _skill_panel_expanded = not _skill_panel_expanded
    _render_skill_panel()
end

---Test/introspection: query whether the skill panel is currently expanded.
---@return boolean
function UI_Decision._is_skill_panel_expanded()
    return _skill_panel_expanded
end

---Get the skill_name registered for a given panel slot index (1-based).
---Returns nil when the slot is unbound.
---@param slot integer
---@return string|nil
function UI_Decision._skill_slot(slot)
    return _skill_slots[slot]
end

-- ============================================================
-- Active-relics panel (Phase 2H-36)
-- ============================================================
-- Mirrors the skills-panel pattern. Each slot stores the full button
-- metadata from ActiveRelics.get_available so onRelicBtnNClick can
-- discriminate between Fang melee, Fang ranged, and Spelleater Mask
-- without re-querying.
local _active_relic_slots = {}
local ACTIVE_RELIC_MAX_SLOTS = 4
local _relic_panel_expanded = false
local RELIC_PANEL_COLLAPSED_WIDTH = 160
local RELIC_PANEL_WIDTH_PER_RELIC = 148

local function _render_relic_panel()
    local count = 0
    for i = 1, ACTIVE_RELIC_MAX_SLOTS do
        if _active_relic_slots[i] then
            count = count + 1
        end
    end
    if count == 0 then
        UI.setAttribute("engineActiveRelics", "active", "false")
        return
    end
    local arrow = _relic_panel_expanded and "▼" or "▶"
    UI.setAttribute("engineRelicsToggle", "text", "Relics (" .. count .. ") " .. arrow)
    for i = 1, ACTIVE_RELIC_MAX_SLOTS do
        local id = "engineRelicBtn" .. i
        local active = _relic_panel_expanded and _active_relic_slots[i] ~= nil
        UI.setAttribute(id, "active", active and "true" or "false")
    end
    local width = RELIC_PANEL_COLLAPSED_WIDTH
    if _relic_panel_expanded then
        width = width + RELIC_PANEL_WIDTH_PER_RELIC * count
    end
    UI.setAttribute("engineActiveRelics", "width", tostring(width))
    UI.setAttribute("engineActiveRelics", "active", "true")
end

---Populate and show the active-relic HUD panel. Always collapsed when
---first shown — the player must click the toggle to reveal the per-relic
---buttons. Pass an empty list to hide the panel entirely.
---@param buttons table[] Array of {button_id, label, relic_name, kind, attack_type?}
function UI_Decision._show_active_relic_panel(buttons)
    buttons = buttons or {}
    _active_relic_slots = {}
    _relic_panel_expanded = false
    if #buttons == 0 then
        UI.setAttribute("engineActiveRelics", "active", "false")
        return
    end
    for i = 1, ACTIVE_RELIC_MAX_SLOTS do
        local entry = buttons[i]
        if entry then
            _active_relic_slots[i] = entry
            UI.setAttribute("engineRelicBtn" .. i, "text", entry.label or entry.relic_name)
        end
    end
    _render_relic_panel()
end

function UI_Decision._toggle_relic_panel()
    if next(_active_relic_slots) == nil then
        return
    end
    _relic_panel_expanded = not _relic_panel_expanded
    _render_relic_panel()
end

---@return boolean
function UI_Decision._is_relic_panel_expanded()
    return _relic_panel_expanded
end

---Get the active-relic button entry for a given panel slot index (1-based).
---@param slot integer
---@return table|nil
function UI_Decision._relic_slot(slot)
    return _active_relic_slots[slot]
end

-- ============================================================
-- Legacy-ability panel (S28 Stage E)
-- ============================================================
-- Mirrors the active-relics panel exactly. Each slot stores the full
-- button metadata from Legacies.get_available_actions so
-- onLegacyBtnNClick can route without re-querying. To raise the cap:
-- bump the constant AND add the matching engineLegacyBtnN XML element
-- above + onLegacyBtnNClick handler below + .luacheckrc whitelist entry.
local _legacy_slots = {}
local LEGACY_PANEL_MAX_SLOTS = 4
local _legacy_panel_expanded = false
local LEGACY_PANEL_COLLAPSED_WIDTH = 160
local LEGACY_PANEL_WIDTH_PER_ENTRY = 148

local function _render_legacy_panel()
    local count = 0
    for i = 1, LEGACY_PANEL_MAX_SLOTS do
        if _legacy_slots[i] then
            count = count + 1
        end
    end
    if count == 0 then
        UI.setAttribute("engineLegacies", "active", "false")
        return
    end
    local arrow = _legacy_panel_expanded and "▼" or "▶"
    UI.setAttribute("engineLegaciesToggle", "text", "Legacy (" .. count .. ") " .. arrow)
    for i = 1, LEGACY_PANEL_MAX_SLOTS do
        local id = "engineLegacyBtn" .. i
        local active = _legacy_panel_expanded and _legacy_slots[i] ~= nil
        UI.setAttribute(id, "active", active and "true" or "false")
    end
    local width = LEGACY_PANEL_COLLAPSED_WIDTH
    if _legacy_panel_expanded then
        width = width + LEGACY_PANEL_WIDTH_PER_ENTRY * count
    end
    UI.setAttribute("engineLegacies", "width", tostring(width))
    UI.setAttribute("engineLegacies", "active", "true")
end

---Populate and show the legacy-ability HUD panel. Always collapsed when
---first shown — the player clicks the toggle to reveal the per-ability
---buttons. Pass an empty list to hide the panel entirely.
---@param buttons table[] Array of {button_id, label, legacy_name, kind}
function UI_Decision._show_legacy_panel(buttons)
    buttons = buttons or {}
    _legacy_slots = {}
    _legacy_panel_expanded = false
    if #buttons == 0 then
        UI.setAttribute("engineLegacies", "active", "false")
        return
    end
    for i = 1, LEGACY_PANEL_MAX_SLOTS do
        local entry = buttons[i]
        if entry then
            _legacy_slots[i] = entry
            UI.setAttribute("engineLegacyBtn" .. i, "text", entry.label or entry.legacy_name)
        end
    end
    _render_legacy_panel()
end

function UI_Decision._toggle_legacy_panel()
    if next(_legacy_slots) == nil then
        return
    end
    _legacy_panel_expanded = not _legacy_panel_expanded
    _render_legacy_panel()
end

---@return boolean
function UI_Decision._is_legacy_panel_expanded()
    return _legacy_panel_expanded
end

---Get the legacy button entry for a given panel slot index (1-based).
---@param slot integer
---@return table|nil
function UI_Decision._legacy_slot(slot)
    return _legacy_slots[slot]
end

---Take the three ACTION-HUD panels down and forget their contents.
---
---Deliberately NOT folded into `UI_Decision.hide()`. hide() runs on every
---single resolve, and these three are re-surfaced only by
---`_show_action_choose_action` -- clearing them there would blank the panels
---mid-activation, on every prompt the flow raises between the action prompt and
---the player's answer. `_show_hud_prompt`'s default-hide pass already covers the
---per-prompt case (it writes active="false" for all three), and that is the
---right granularity for a prompt.
---
---A GAME BOUNDARY is the case neither of those covers. `Setup.reset_for_new_game`
---calls this beside `UI_Decision.hide()`: measured, all three survived the reset
---holding the previous game's unit's skills / relics / legacy abilities and
---stayed active="true" on screen. The clicks are inert (every handler gates on a
---live `action_choose_action`), so the harm is visual -- but it self-heals only
---at game 2's first `_show_hud_prompt`, i.e. not before the setup_ready prompt.
---The reload path is immune only by accident: main.lua rebuilds the whole XmlUI
---with `UI.setXml`, while the reset does not and runtime attributes survive.
function UI_Decision.reset_action_panels()
    _skill_slots = {}
    _skill_panel_expanded = false
    _active_relic_slots = {}
    _relic_panel_expanded = false
    _legacy_slots = {}
    _legacy_panel_expanded = false
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
    UI.setAttribute("engineLegacies", "active", "false")
end

-- ============================================================
-- Spelleater spell-pick popup (Phase 2H-36)
-- ============================================================
local _spell_pick_slots = {}
local SPELL_PICK_MAX_SLOTS = 6

local function _hide_spell_pick_panel()
    _spell_pick_slots = {}
    UI.setAttribute("engineSpellPick", "active", "false")
    -- Audit Item 6: engineSpellPick lists the caster's OWN hand spells
    -- (Spelleater) -- clear its per-player visibility alongside the panel.
    -- UNCONDITIONAL: see UI_Decision.VISIBILITY_PANEL_IDS.
    UI.setAttribute("engineSpellPick", "visibility", "")
    for i = 1, SPELL_PICK_MAX_SLOTS do
        UI.setAttribute("engineSpellPickBtn" .. i, "active", "false")
    end
end

---Populate and show the spell-pick popup with the given spell names.
---@param spells string[] Spell names to list as buttons
function UI_Decision._show_spell_pick_panel(spells)
    spells = spells or {}
    _spell_pick_slots = {}
    if #spells == 0 then
        _hide_spell_pick_panel()
        return
    end
    for i = 1, SPELL_PICK_MAX_SLOTS do
        local name = spells[i]
        if name then
            _spell_pick_slots[i] = name
            UI.setAttribute("engineSpellPickBtn" .. i, "text", name)
            UI.setAttribute("engineSpellPickBtn" .. i, "active", "true")
        else
            UI.setAttribute("engineSpellPickBtn" .. i, "active", "false")
        end
    end
    UI.setAttribute("engineSpellPick", "active", "true")
    -- Audit Item 6: hidden-information leak fix -- this popup lists the
    -- caster's own hand, so it needs the SAME per-player visibility as
    -- enginePrompt, using the same owner (_current_prompt_owner is already
    -- set by the time this runs: every caller shows _show_hud_prompt --
    -- which reads it for enginePrompt's own visibility -- before this).
    if State.hot_seat == false then
        UI.setAttribute("engineSpellPick", "visibility", _prompt_visibility_color())
    end
end

---@param slot integer
---@return string|nil
function UI_Decision._spell_pick_slot(slot)
    return _spell_pick_slots[slot]
end

-- ============================================================
-- Swift-reaction picker popup (Phase 2H-49)
-- ============================================================
-- _swift_reaction_slots / _card_pick_values are declared earlier in the
-- file (ahead of _hide_reactive_popups) — see the comment there.
local SWIFT_REACTION_MAX_SLOTS = 6

local function _hide_swift_reaction_panel()
    _swift_reaction_slots = {}
    _card_pick_values = {}
    _card_pick_state = nil
    UI.setAttribute("engineSwiftReaction", "active", "false")
    -- Audit Item 6: this popup can list the responder's own hand -- clear
    -- its per-player visibility alongside the panel.
    -- UNCONDITIONAL: see UI_Decision.VISIBILITY_PANEL_IDS.
    UI.setAttribute("engineSwiftReaction", "visibility", "")
    for i = 1, SWIFT_REACTION_MAX_SLOTS do
        UI.setAttribute("engineSwiftReactionBtn" .. i, "active", "false")
    end
end

---Populate and show the swift-reaction popup with the given swift names.
---Naming a card is ALL this popup does: door 9's answer callback (S32)
---then walks the def's own target shape (target_slots / target_filter)
---through Phases._walk_target_slots -- Rush of Salvation's two-slot walk
---(unit, then the S34 anchored position drag) runs there, and Back for
---More's card_name slot did first. Counter-spells / reversion still
---auto-derive their targets from the trigger context. No separate
---"swift_target_pick" decision type exists or is planned -- the 2H-49
---comment that used to promise one here predates the answer protocol.
---Also resets _card_pick_values (review fix): this is the single render
---path both the plain swift_reaction flow and _show_card_pick_panel go
---through, so resetting it here guarantees a plain swift_reaction render
---can never resolve through a stale _card_pick_values entry left behind
---by an earlier _show_card_pick_panel call.
---@param swifts string[] Swift card names to list as buttons
function UI_Decision._show_swift_reaction_panel(swifts)
    swifts = swifts or {}
    _swift_reaction_slots = {}
    _card_pick_values = {}
    -- Fix round 1, finding 2: clear any leftover pagination state too --
    -- this is the single render path both the plain swift_reaction flow
    -- (which knows nothing about pagination) and _show_card_pick_panel /
    -- _render_card_pick_page go through, so a plain swift_reaction render
    -- must never leave a stale _card_pick_state around for a later "More"
    -- click to misinterpret. _render_card_pick_page (below) re-sets this
    -- immediately after calling this function, so paging is unaffected.
    _card_pick_state = nil
    if #swifts == 0 then
        _hide_swift_reaction_panel()
        return
    end
    for i = 1, SWIFT_REACTION_MAX_SLOTS do
        local name = swifts[i]
        if name then
            _swift_reaction_slots[i] = name
            UI.setAttribute("engineSwiftReactionBtn" .. i, "text", name)
            UI.setAttribute("engineSwiftReactionBtn" .. i, "active", "true")
        else
            UI.setAttribute("engineSwiftReactionBtn" .. i, "active", "false")
        end
    end
    UI.setAttribute("engineSwiftReaction", "active", "true")
    -- Audit Item 6: hidden-information leak fix -- this popup lists the
    -- responder's own hand (swift cards, or a generic card-pick), so it
    -- needs the SAME per-player visibility as enginePrompt. Every caller
    -- shows _show_hud_prompt (which sets _current_prompt_owner /
    -- enginePrompt's own visibility) before reaching this function.
    if State.hot_seat == false then
        UI.setAttribute("engineSwiftReaction", "visibility", _prompt_visibility_color())
    end
end

-- ============================================================
-- Generic N-slot card-pick panel (Task B3 piece 1) — thin alias over the
-- swift-reaction picker above. Phase C decision types that need to offer
-- the player a small set of named card choices reuse the SAME 6-slot
-- panel/XML instead of standing up a new picker: pending_decision types
-- that want in must be listed in CARD_PICK_TYPES (checked by
-- _on_swift_reaction_slot_click's click gate below), which
-- _show_card_pick_panel registers automatically via opts.decision_type.
-- ============================================================

---Pending-decision types whose engineSwiftReactionBtnN clicks should
---resolve the decision. "swift_reaction" is the panel's original owner;
---_show_card_pick_panel adds any further type passed via opts so new
---callers don't need a manual edit here.
local CARD_PICK_TYPES = {
    swift_reaction = true,
    -- S79 (R-28): the quiet-point window answers off the same panel.
    proactive_swift_window = true,
}

---Render the current page of a paginated card-pick (fix round 1, 2026-08-04
---Phase C Task 5 review, finding 2). _card_pick_state.labels/values hold
---EVERY valid entry, already resolved to (label, value) pairs by
---_show_card_pick_panel; this slices a (SWIFT_REACTION_MAX_SLOTS - 1)-sized
---window starting at the current page into the SAME 6 physical buttons the
---non-paginated path uses, and paints the LAST slot as a "More" control
---(the _CARD_PICK_MORE sentinel — a table, so it can never collide with a
---real card_name string) that advances the page instead of resolving --
---handled by _on_swift_reaction_slot_click below. Wraps back to page 1
---after the last page so every entry stays reachable by repeated clicks,
---with no separate "back" control needed.
---@return nil
local function _render_card_pick_page()
    local state = _card_pick_state
    if not state then
        return
    end
    local page_size = SWIFT_REACTION_MAX_SLOTS - 1
    local total = #state.values
    local total_pages = math.max(1, math.ceil(total / page_size))
    if state.page > total_pages then
        state.page = 1
    end
    local start_i = (state.page - 1) * page_size + 1
    local labels = {}
    local values = {}
    for slot = 1, page_size do
        local idx = start_i + slot - 1
        if idx <= total then
            labels[slot] = state.labels[idx]
            values[slot] = state.values[idx]
        end
    end
    labels[SWIFT_REACTION_MAX_SLOTS] = "More >> (" .. state.page .. "/" .. total_pages .. ")"
    values[SWIFT_REACTION_MAX_SLOTS] = _CARD_PICK_MORE
    UI.setAttribute("engineSwiftReactionTitle", "text", state.title)
    UI_Decision._show_swift_reaction_panel(labels)
    -- _show_swift_reaction_panel just cleared _card_pick_state (it does so
    -- defensively for the plain swift_reaction path, which knows nothing
    -- about pagination) and _card_pick_values -- restore/repopulate both,
    -- in the same "populate after _show_swift_reaction_panel" order the
    -- non-paginated path below uses, for the same reason (that call resets
    -- them on every render).
    _card_pick_state = state
    _card_pick_values = values
end

---Show the shared N-slot card-pick popup (aliases the swift-reaction
---panel) with an arbitrary title and entry list. PAGINATES across the
---panel's SWIFT_REACTION_MAX_SLOTS real buttons — rather than truncating —
---when there are more valid entries than slots (fix round 1, 2026-08-04
---Phase C Task 5 review, finding 2): Config.STARTING_HAND_SIZE is 7 and no
---hand-size limit exists anywhere in the engine, so a caller offering "any
---card in hand" (Relentless Surge is the concrete case that exposed this)
---can legitimately have more entries than the panel has slots on the very
---first activation of the game — a truncated legal choice is a correctness
---bug, not cosmetic overflow. The panel's LAST slot becomes a "More"
---control that cycles pages (wrapping back to page 1 after the last)
---instead of resolving, reusing the SAME 6 physical buttons — no new
---XML/picker (G4). A render with <= SWIFT_REACTION_MAX_SLOTS valid entries
---is byte-identical to before this fix (single page, no More control).
---
---Review fix (major): the DISPLAYED label and the RESOLVED value are kept
---separate, mirroring _show_discard_pick_panel (the sibling picker this
---task pointed at), which stores the whole entry and decorates only the
---button text. .label decorates display only; the value the decision
---callback receives is always entry.name (falling back to entry.label,
---then the raw entry for plain strings) — never the decorated label. Both
---are built in ONE pass, densely: an entry that resolves to neither a
---label nor a value is skipped (with a warning) rather than leaving a hole
---in the slot arrays. Fix round 1: this pass now walks the WHOLE `entries`
---array (not just the first SWIFT_REACTION_MAX_SLOTS) so an invalid entry
---past the old cutoff still gets its warning and a valid one past it is
---still counted -- paging decides layout, not the raw entries length.
---
---Audit Item 2 fix: the n == 0 (no valid entries) path used to `return`
---early WITHOUT hiding the panel and BEFORE registering opts.decision_type
----- except the registration line ran unconditionally at the TOP of the
---function, ahead of this check, so a caller's decision_type still landed
---in CARD_PICK_TYPES even on a render that painted nothing. Combined with
---the early return leaving the PREVIOUS prompt's rendered slot buttons and
---_card_pick_values live, a later slot click could resolve the NEW
---(unrendered) decision with the OLD prompt's stale card value -- proven by
---probe: a pick_B decision resolved with pick_A's "Bone Shard". Now: the
---registration happens AFTER this check (so an unrendered decision_type
---never becomes clickable), the panel is actively hidden via
---_hide_swift_reaction_panel() (clearing both slot maps and every slot
---button, not merely skipping the write), and the function reports whether
---it actually rendered via its return value -- a caller that raised a
---decision expecting a picker can detect a `false` and fall back instead of
---leaving the decision unresolvable.
---@param title string Popup title text (engineSwiftReactionTitle)
---@param entries table[] Array of string, or {label?: string, name?: string}
---  tables. label decorates the button only; name (or label if name is
---  absent) is the value the decision resolves with.
---@param opts? table {decision_type?: string} — registers the type in
---  CARD_PICK_TYPES so its slot clicks resolve the decision.
---@return boolean rendered `true` if the panel was painted, `false` if
---  there were no valid entries (and the panel was hidden instead).
function UI_Decision._show_card_pick_panel(title, entries, opts)
    opts = opts or {}
    entries = entries or {}
    local labels = {}
    local values = {}
    local n = 0
    for i = 1, #entries do
        local entry = entries[i]
        if entry ~= nil then
            local label, value
            if type(entry) == "table" then
                label = entry.label or entry.name
                value = entry.name or entry.label
            else
                label = entry
                value = entry
            end
            if label then
                n = n + 1
                labels[n] = label
                values[n] = value
            elseif printToAll then
                printToAll(
                    "Card-pick entry #" .. i .. " has neither .label nor .name — skipped.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        end
    end
    if n == 0 then
        if printToAll then
            printToAll("Card-pick panel '" .. tostring(title) .. "' has no valid entries — nothing shown.", {
                r = 1,
                g = 0.4,
                b = 0.4,
            })
        end
        _hide_swift_reaction_panel()
        return false
    end
    if opts.decision_type then
        CARD_PICK_TYPES[opts.decision_type] = true
    end
    if n > SWIFT_REACTION_MAX_SLOTS then
        if printToAll then
            printToAll(
                "This choice has "
                    .. n
                    .. " options — showing "
                    .. (SWIFT_REACTION_MAX_SLOTS - 1)
                    .. " per page; click More to see the rest.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        _card_pick_state = { title = title or "SWIFT REACTION", labels = labels, values = values, page = 1 }
        _render_card_pick_page()
        return true
    end
    _card_pick_state = nil
    UI.setAttribute("engineSwiftReactionTitle", "text", title or "SWIFT REACTION")
    UI_Decision._show_swift_reaction_panel(labels)
    -- Populate AFTER _show_swift_reaction_panel: that call resets
    -- _card_pick_values to {} on every render (including the plain
    -- swift_reaction path), so this must run after it or the values would
    -- be wiped immediately.
    _card_pick_values = values
    return true
end

---@param slot integer
---@return string|nil
function UI_Decision._swift_reaction_slot(slot)
    return _swift_reaction_slots[slot]
end

-- ============================================================
-- Knockback picker popup (Phase 2H-50 §60)
-- Decline + 1..max_inches buttons. The on_resolve callback (stashed
-- in pending_decision.context) gets the picked distance (0 = decline).
-- Hide-on-resolve is inlined in UI_Decision.hide() above (forward-
-- declaration ordering).
-- ============================================================
local KNOCKBACK_MAX_INCHES = 5
-- S93 (M6 fix round #9): the panel's top button, read by the bot (bot.lua
-- S3.buttons) so the two never disagree.
UI_Decision.KNOCKBACK_MAX_INCHES = KNOCKBACK_MAX_INCHES

---Populate and show the Knockback popup with N+1 buttons (Decline + 1..N).
---@param max_inches integer Number of distance buttons to expose (1..N)
---@param title? string Optional title override (default "KNOCKBACK")
function UI_Decision._show_knockback_panel(max_inches, title)
    max_inches = max_inches or 1
    if max_inches > KNOCKBACK_MAX_INCHES then
        max_inches = KNOCKBACK_MAX_INCHES
    end
    UI.setAttribute("engineKnockbackTitle", "text", title or "KNOCKBACK")
    UI.setAttribute("engineKnockbackBtn0", "active", "true")
    for i = 1, KNOCKBACK_MAX_INCHES do
        UI.setAttribute("engineKnockbackBtn" .. i, "active", i <= max_inches and "true" or "false")
    end
    UI.setAttribute("engineKnockback", "active", "true")
end

-- ============================================================
-- Discard-spell picker popup (Phase 2H-42 — Spell Recall / Ring of Time)
-- ============================================================
local _discard_pick_slots = {}
local DISCARD_PICK_MAX_SLOTS = 6

local function _hide_discard_pick_panel()
    _discard_pick_slots = {}
    UI.setAttribute("engineDiscardPick", "active", "false")
    -- Audit Item 6: this popup enumerates both players' discards -- clear
    -- its per-player visibility alongside the panel.
    -- UNCONDITIONAL: see UI_Decision.VISIBILITY_PANEL_IDS.
    UI.setAttribute("engineDiscardPick", "visibility", "")
    for i = 1, DISCARD_PICK_MAX_SLOTS do
        UI.setAttribute("engineDiscardPickBtn" .. i, "active", "false")
    end
end

---Populate and show the discard-spell picker popup. Each entry is
---{name, has_target}; entries with has_target=true are rendered with
---a "(needs target)" suffix and interactable=false (v1 limitation:
---spells that need targets aren't supported yet — v2 carry-over).
---@param entries table[] Array of {name, has_target}
function UI_Decision._show_discard_pick_panel(entries)
    entries = entries or {}
    _discard_pick_slots = {}
    if #entries == 0 then
        _hide_discard_pick_panel()
        return
    end
    -- Wording is deliberately generic: this panel is shared by Spell Recall
    -- (spells), Reforge (attachments) and Necromancy (basic Fallen units), and
    -- it TRUNCATES rather than paginating. Every caller de-dups by name and
    -- their pools are small enough that this can't fire today (Necromancy's is
    -- 5 distinct cards, the whole Fallen basic roster) — a caller with a
    -- larger pool needs the paginating _show_card_pick_panel instead.
    if #entries > DISCARD_PICK_MAX_SLOTS and printToAll then
        printToAll(
            "Discard contains " .. #entries .. " eligible cards — only first " .. DISCARD_PICK_MAX_SLOTS .. " shown.",
            { r = 1, g = 0.7, b = 0.4 }
        )
    end
    -- Resolve viewer (bearer's owner) so labels can mark opponent entries.
    local viewer_key
    local d = State.pending_decision
    if d and d.type == "action_select_skill_discard_spell" then
        viewer_key = d.player_key
    end
    for i = 1, DISCARD_PICK_MAX_SLOTS do
        local entry = entries[i]
        if entry then
            _discard_pick_slots[i] = entry
            local label = entry.name
            if viewer_key and entry.from_player and entry.from_player ~= viewer_key then
                label = label .. " [opp]"
            end
            -- Phase 2H-43 v2: target-needing spells are clickable; the suffix
            -- "(pick target)" signals that a second prompt will follow.
            if entry.has_target then
                label = label .. " (pick target)"
            end
            UI.setAttribute("engineDiscardPickBtn" .. i, "text", label)
            UI.setAttribute("engineDiscardPickBtn" .. i, "active", "true")
            UI.setAttribute("engineDiscardPickBtn" .. i, "interactable", "true")
        else
            UI.setAttribute("engineDiscardPickBtn" .. i, "active", "false")
        end
    end
    UI.setAttribute("engineDiscardPick", "active", "true")
    -- Audit Item 6: hidden-information leak fix -- this popup can list the
    -- viewer's OWN discard (and the opponent's, labelled [opp]), so it
    -- needs the SAME per-player visibility as enginePrompt. Every caller
    -- shows _show_hud_prompt (which sets _current_prompt_owner) before
    -- reaching this function.
    if State.hot_seat == false then
        UI.setAttribute("engineDiscardPick", "visibility", _prompt_visibility_color())
    end
end

---@param slot integer
---@return table|nil {name, has_target}
function UI_Decision._discard_pick_slot(slot)
    return _discard_pick_slots[slot]
end

-- ============================================================
-- Decision-type → button choice mapping
-- ============================================================

local DECISION_BTN_CHOICES = {
    -- setup_ready: btn1 emits "start_game" — the post-seeker-confirm Start
    -- the Game prompt that boots Phases.start_game (mulligan + bid).
    setup_ready = { "start_game" },
    mulligan = { "keep", "mulligan" },
    setup_bid_choice = { "deployment_zone", "initiative" },
    -- setup_bid_tiebreak_roll has no buttons — the decision resolves with
    -- the rolled value once Combat.await_player_roll detects the physical
    -- die coming to rest.
    -- deployment_zone_choice resolves via the 4 battlefield corner buttons in
    -- setup.lua (onChooseDeploymentZone_N) rather than HUD buttons.
    initiative_bid_challenger = { "pass" },
    initiative_bid_holder = { "forfeit" },
    -- S25 Stage C turn-order prompts. deploy_order (D4, game_rules.md:120) and
    -- action_first_activator (D5, :148) both ask the initiative holder who goes
    -- first, so both use the same envelope: btn1 = "I go first", btn2 = "the
    -- opponent goes first" (D5 labels btn2 "Defer", which is the same thing --
    -- see Phases._prompt_first_activator).
    --
    -- REMAPPED at render time by _show_deploy_order /
    -- _show_action_first_activator from the live initiative holder, exactly as
    -- end_phase_claim_order does. These literals are the player1-has-initiative
    -- case and the fallback if a click ever arrives before a render.
    --
    -- Table envelopes (G4): the callbacks test `choice.first`, never the
    -- table's truthiness.
    deploy_order = { { first = "player1" }, { first = "player2" } },
    action_first_activator = { { first = "player1" }, { first = "player2" } },
    -- S66 (G3, section 14.4): the initiative seat picks WHICH SIDE resolves
    -- its concurrent triggers first -- btn1 the initiative seat, btn2 the
    -- other; REMAPPED at render time by _show_concurrent_trigger_side from
    -- the live initiative holder (the end_phase_claim_order shape). The order
    -- prompt's slots resolve { card_name = <trigger key> } through the
    -- card-pick panel; its one HUD button keeps the default order.
    concurrent_trigger_side = { "player1", "player2" },
    concurrent_trigger_order = { "default" },
    -- S290 (December 2026 FAQ p51): btn1 = the asking (initiative) seat's effect
    -- first, btn2 = the other seat's; REMAPPED at render time by
    -- _show_defeat_effect_order from the decision's seat.
    defeat_effect_order = { "player1", "player2" },
    -- deploy_select: btn1 emits "done_staging" (the Phases handler maps that to
    -- pass-when-empty / advance-to-placing-when-staged>0). Label is set
    -- dynamically in _show_deploy_select.
    deploy_select = { "done_staging" },
    -- deploy_place: btn1 emits "done" — emergency exit when standees can't be
    -- bound. Force-finishes placement; S103: an unplaced staged card goes back
    -- to the hand (a Seeker to its zone) with its echo refunded
    -- (Bridge.unstage_unit), then the item-equip step opens (S292 ring F22:
    -- Phases._prompt_deploy_equip, which hands off by itself when nothing can be
    -- equipped or swapped). The HUD renders no button for it; the bot's
    -- fallback answer is this "done".
    deploy_place = { "done" },
    -- Phase 2H-45 deploy item-equip sub-phase. deploy_equip_select btn1 =
    -- "done" hands off to the next player; the actual equip flow comes from
    -- dropping an attachment card. deploy_equip_target btn1 = "cancel"
    -- aborts the target picker; clicks come from per-unit Target buttons.
    --
    -- S25 Stage C (D7): btn2 opens the ally<->ally attachment swap. Table
    -- envelope (G4) -- the Phases callback tests `choice.swap`, never the
    -- table's truthiness, because a bare value in this slot is exactly how the
    -- Overwatch "No" button shipped firing the shot. Rendered only when
    -- context.can_swap (see _show_deploy_equip_select); the entry stays here
    -- regardless so the slot is never a dead button when it IS rendered.
    deploy_equip_select = { "done", { swap = true } },
    deploy_equip_target = { "cancel" },
    -- The two swap pickers resolve from per-unit Target buttons
    -- (onUnitTargetClick -> { target_id }); btn1 is the way back out. Table
    -- envelopes for the same reason, and because the Phases callbacks
    -- distinguish `choice.cancel` from `choice.target_id` by FIELD.
    deploy_swap_source = { { cancel = true } },
    deploy_swap_target = { { cancel = true } },
    -- btn1 = "end" (End Activation), btn2 = "undo" (revert the last move when
    -- State.undo_available — label set dynamically in _show_action_choose_action).
    action_choose_action = { "end", "undo" },
    -- btn1 is "cancel" for single-target spells. For multi-target
    -- (max_targets > 1) the picker shows btn1 = "Done" + btn2 = "Cancel";
    -- btn1 is special-cased in onDecisionBtn1 to resolve with the
    -- accumulated context.selected list, btn2 falls through to "cancel".
    --
    -- ⚠️ S31: both rows STAY, but the Cancel is not always PAINTED. A raise
    -- carrying `context.mandatory` (a compelled unit slot -- Barter's ally
    -- picker) suppresses it: btn1 at single arity, btn2 at multi. The rows must
    -- not be deleted for that case -- the engine's bounded re-raise in
    -- Phases._prompt_spell_target is what enforces "must choose", and deleting
    -- a row would leave every ORDINARY raise of this type with a dead button.
    action_select_spell_target = { "cancel", "cancel" },
    -- btn1 = "cancel" for single-select skills. For multi-target skills
    -- (Onslaught/Sweep, max_targets > 1) the picker shows btn1 = "Done" +
    -- btn2 = "Cancel"; btn1 is special-cased in onDecisionBtn1 to resolve
    -- with the accumulated context.selected list, btn2 falls through to "cancel".
    action_select_skill_target = { "cancel", "cancel" },
    -- Phase 2H-41: position-pick prompt for Teleport-style skills. Cancel
    -- aborts; the destination itself is resolved by a standee drop, not a
    -- HUD button.
    action_select_skill_position = { "cancel" },
    -- Phase 2H-42: discard-spell-pick prompt for Spell Recall / Ring of
    -- Time. Cancel via HUD button; slot clicks come from
    -- onDiscardPickBtnNClick globals.
    action_select_skill_discard_spell = { { choice = "cancel" } },
    -- Phase 2H-46 Reforge picker chain. Item picker btn1 = cancel via the
    -- {choice="cancel"} envelope (item slots click through onDiscardPickBtnNClick);
    -- target picker btn1 = "cancel" (target clicks come from per-unit
    -- Target buttons + show_equip_confirm flow).
    action_select_skill_reforge_item = { { choice = "cancel" } },
    action_select_skill_reforge_target = { "cancel" },
    -- S24 Stage 7 Necromancy. Shares the discard-pick panel with Spell Recall
    -- and Reforge (a discard pile is public information, so no card-pick
    -- panel and no hidden-info gating problem); btn1 cancels via the same
    -- {choice="cancel"} envelope those two use, slot clicks come from
    -- onDiscardPickBtnNClick.
    action_select_skill_necromancy = { { choice = "cancel" } },
    -- S24 Stage 7 Call Spellbound step 1: btn1 = "Decline" → "decline". The
    -- card pick itself comes from a swift-reaction slot click
    -- (onSwiftReactionBtnNClick), resolving { card_name = ... } via
    -- CARD_PICK_TYPES — the deck is hidden information, so this one uses the
    -- shared card-pick panel, not the discard panel above.
    action_select_skill_call_spellbound = { "decline" },
    -- Step 2: btn1 = "Deploy" → {mode="deploy"}, btn2 = "Add to hand" →
    -- {mode="hand"}. Table envelopes (G4) so the callback tests choice.mode
    -- rather than the table's truthiness, and so btn2 fires at all —
    -- onDecisionBtn2 only resolves for a truthy choices[2]. There is no
    -- Cancel: the printed text makes hand the "Otherwise" fallback, not a
    -- third option, so the card can never strand.
    action_select_skill_call_spellbound_mode = { { mode = "deploy" }, { mode = "hand" } },
    -- Drag-based charge with 2+ adjacent enemies at the drop point: player
    -- picks which to charge. Cancel snaps the standee back to origin.
    action_charge_pick_target = { "cancel" },
    relic_claim = { { pass = true } },
    -- end_phase_claim_order: set dynamically in _show_end_phase_claim_order
    -- relic_claim_source: btn2 = "From Deck" handled specially in onDecisionBtn2
    -- Phase 2H-36 active-relic prompts: btn1 cancels the relic flow.
    action_use_fang = { "cancel" },
    action_use_spelleater = { "cancel" },
    -- everkeep_reliquary: btn2 = "Pass" (skip the swap); the actual pick
    -- comes from clicking a relic display card.
    everkeep_reliquary = { nil, "pass" },
    -- damage_absorb: btn1 = "Absorb" → {absorb=true}, btn2 = "Decline" → {absorb=false}.
    -- Used by Martyr's Vexillum (relic), Protection skill, and future Swift
    -- "ignore N damage" spells.
    damage_absorb = { { absorb = true }, { absorb = false } },
    -- distract: btn1 = "Yes" → {distract=true}, btn2 = "No" → {distract=false}.
    -- Table envelopes (not bare true/false) so the No button resolves —
    -- onDecisionBtn2 only fires for a truthy choices[2].
    distract = { { distract = true }, { distract = false } },
    -- persist: btn1 = "Yes" → {persist=true}, btn2 = "No" → {persist=false}.
    -- Same table-envelope reason as distract (plain Yes/No, no target picker).
    persist = { { persist = true }, { persist = false } },
    -- hammerhafts_heritage_draw (S43 / CA-50): btn1 = "Draw" → {draw=true},
    -- btn2 = "Decline" → {draw=false}. Same table-envelope reason as persist,
    -- and the callback tests `choice.draw == true` specifically: under
    -- State._decision_auto_resolver the queue is bypassed and a resolver that
    -- does not know this type answers with something that has no `.draw`, which
    -- must mean "no draw" rather than "draw".
    hammerhafts_heritage_draw = { { draw = true }, { draw = false } },
    -- overwatch (S21 Part 3): btn1 = "Yes" → {overwatch=true}, btn2 = "No" →
    -- {overwatch=false}. Same table-envelope reason as persist — a bare `false`
    -- would leave the No button unable to resolve anything.
    overwatch = { { overwatch = true }, { overwatch = false } },
    -- retaliation_offer (S52 CA-26): btn1 = "Retaliate" → {retaliate=true},
    -- btn2 = "Forfeit" → {retaliate=false}. Same table-envelope reason as
    -- overwatch (G4) — a bare `false` in slot 2 leaves onDecisionBtn2 unable to
    -- resolve, so Forfeit would be a dead button. Combat.resolve_retaliation
    -- forfeits ONLY on `choice.retaliate == false` or a bare `false` (R-S52-9);
    -- anything else swings.
    retaliation_offer = { { retaliate = true }, { retaliate = false } },
    -- spell_immunity (S24 Stage 6): btn1 = "Ignore" → {ignore=true}, btn2 =
    -- "Allow" → {ignore=false}. Raised at spell RESOLUTION time (after the
    -- counter-spell window, before the resolver runs) at the DEFENDER's seat.
    -- Same table-envelope reason as persist/overwatch, and here the failure
    -- mode is at its worst: with a bare `false` in slot 2, onDecisionBtn2's
    -- `if choices[2]` never fires, so "Allow" is a DEAD button and the only
    -- way out of the prompt is to ignore the spell. Spells.check_spell_immunity
    -- reads choice.ignore — the envelope FIELD, never the table's truthiness.
    spell_immunity = { { ignore = true }, { ignore = false } },
    -- deaths_whisper (Phase C Task 1 / C1): btn1 = "Bottom" → {place="bottom"},
    -- btn2 = "Keep on top" → {place="top"}. Table envelopes so the callback can
    -- test choice.place rather than a bare truthy/falsy value (G4).
    deaths_whisper = { { place = "bottom" }, { place = "top" } },
    -- call_the_fallen (Phase C Task 3 / C2): btn1 = "Decline" → "decline".
    -- The card pick itself comes from a swift-reaction slot click
    -- (onSwiftReactionBtnNClick), resolving { card_name = ... } via
    -- CARD_PICK_TYPES — see _show_call_the_fallen.
    call_the_fallen = { "decline" },
    -- liastrum_transmuter (Phase C Task 4 / C3): btn1 = "Decline" → "decline".
    -- The card pick itself comes from a swift-reaction slot click
    -- (onSwiftReactionBtnNClick), resolving { card_name = ... } via
    -- CARD_PICK_TYPES — see _show_liastrum_transmuter. A card needing a
    -- target follows up with the normal action_select_spell_target picker.
    liastrum_transmuter = { "decline" },
    -- echo_of_sarstan (S28 Stage A5): btn1 = "Decline" → "decline". The spell
    -- pick itself comes from a swift-reaction slot click
    -- (onSwiftReactionBtnNClick), resolving { card_name = ... } via
    -- CARD_PICK_TYPES — the caster's DECK is hidden information, so this uses
    -- the shared card-pick panel (which paginates), never the discard panel
    -- (which truncates at 6). The resolver validates the name against its own
    -- `matches` and treats anything else — including this bare "decline"
    -- string, whose .card_name is nil — as a decline, so the deck is left
    -- untouched and the swift still completes exactly once.
    echo_of_sarstan = { "decline" },
    -- runefold_pick (S28 Stage E): btn1 = "Cancel" → "decline" (the LABEL is
    -- "Cancel", unlike relentless_surge below -- nothing is committed at this
    -- step, so "Cancel" is the honest word). The card pick
    -- itself comes from a swift-reaction slot click (onSwiftReactionBtnNClick),
    -- resolving { card_name = ... } via CARD_PICK_TYPES — the PAGINATING panel,
    -- never the discard panel, because a discard pile can hold more than six
    -- distinct basic/elite spells and the discard panel truncates at 6 (G4).
    -- The Phases callback treats anything without a .card_name — including this
    -- bare string — as a cancel, and nothing is spent until the cast commits.
    runefold_pick = { "decline" },
    -- relentless_surge (Phase C Task 5 / C4): btn1 = "Decline" → "decline".
    -- The discard pick itself comes from a swift-reaction slot click
    -- (onSwiftReactionBtnNClick), resolving { card_name = ... } via
    -- CARD_PICK_TYPES — see _show_relentless_surge. A discard is followed by
    -- the EXISTING action_granted_move prompt (its own DECISION_BTN_CHOICES
    -- entry, above) to drive the capped 3" move.
    relentless_surge = { "decline" },
    -- last_wail (Phase C Task 6 / C5): btn1 = "Yes" -> {last_wail=true},
    -- btn2 = "No" -> {last_wail=false}. Table envelopes so the No button
    -- resolves (a bare `false` would leave onDecisionBtn2's `choices[2]`
    -- truthiness check unable to fire it) -- same reason as persist/overwatch.
    last_wail = { { last_wail = true }, { last_wail = false } },
    -- jinx_discard (S24 Stage 9): the discard is MANDATORY, so btn1 is not a
    -- Decline — it is the "let the engine pick" fallback, {auto = true}. A
    -- TABLE ENVELOPE, and deliberately NOT `{ card_name = ... }`: the engine
    -- callback reads choice.card_name and falls back to the last card when it
    -- is absent, which is exactly what this button should do. The envelope is
    -- NOT optional: onDecisionBtn1's gate is `if choices and choices[1] then`
    -- (ui.lua ~:4213), byte-for-byte the same truthiness test as onDecisionBtn2's
    -- `if choices and choices[2] then` (~:4272) -- a bare `false` in slot 1 is
    -- exactly as dead as one in slot 2. (A bare `true` would fire the button,
    -- but then the callback's `type(choice) == "table" and choice.card_name`
    -- read stops being total, which is the other half of why this is a table.)
    jinx_discard = { { auto = true } },
    -- ---------------------------------------------------------------
    -- S24 Stage 8: the orphan legacy reactions. TABLE ENVELOPES on every
    -- two-button entry, without exception. onDecisionBtn2 resolves only for
    -- a truthy choices[2], so a bare `false` there makes the second button
    -- DEAD -- the player's only exit becomes the first button, i.e. the
    -- prompt answers itself with "yes". That shipped once as the S21
    -- Overwatch defect (the No button fired the shot) and again as
    -- spell_immunity's dead Allow button. Every engine callback below tests
    -- the FIELD (choice.place == "bottom", choice.attack, choice.play), never
    -- the envelope's truthiness -- `{ x = false }` is truthy.
    --
    -- The four card-pick types use the bare "decline" string, matching
    -- call_the_fallen / liastrum_transmuter / relentless_surge. Indexing a
    -- string in Lua returns nil rather than throwing, so a callback reading
    -- choice.card_name / choice.ally_id off "decline" cleanly sees nil and
    -- takes its decline path.
    --
    -- andravons_protection (S24 Stage 8): btn1 = "Decline" → "decline"; the
    -- discard itself comes from a card-pick slot click resolving
    -- { card_name = ... } via CARD_PICK_TYPES.
    andravons_protection = { "decline" },
    -- calderas_fist: btn1 = "Decline" → "decline". Both the item AND the
    -- +2/-2 sign come from ONE card-pick slot click -- the engine flattens
    -- every (item, modifier) pair into ctx.options with an opaque key in
    -- `name`, so the panel's { card_name = <key> } is the whole answer. This
    -- is why the three-way choice needs no second decision type.
    calderas_fist = { "decline" },
    -- divine_retribution: btn1 = "Yes" → {attack=true}, btn2 = "No" →
    -- {attack=false}. Both models are fixed by the card, so there is no
    -- picker and no onUnitTargetClick branch; the engine ignores any
    -- choice.retaliator_id the UI might send.
    divine_retribution = { { attack = true }, { attack = false } },
    -- dreadful_command: btn1 = "Decline" → "decline". The ally pick comes
    -- from a card-pick slot click ({ card_name = <unit id> }); everything
    -- after it reuses the EXISTING action_granted_choose prompt.
    dreadful_command = { "decline" },
    -- essence_burst (S72): the burst is MANDATORY ("deal damage ... to one
    -- enemy"), so btn1 is not a Decline -- it is the jinx_discard fallback,
    -- { auto = true }: no card_name, so the engine strikes the first sorted
    -- candidate. A TABLE envelope for the same reason jinx_discard's is one.
    -- The enemy pick itself is a card-pick slot click ({ card_name = <unit id> }).
    essence_burst = { { auto = true } },
    -- soul_sacrifice (S72): btn1 = "Sacrifice" -> {sacrifice=true}, btn2 =
    -- "Pay echo" -> {sacrifice=false}. TABLE envelopes so btn2 resolves (a bare
    -- `false` in slot 2 is a dead button); the engine tests the FIELD
    -- (`choice.sacrifice == true`), never the envelope's truthiness.
    soul_sacrifice = { { sacrifice = true }, { sacrifice = false } },
    -- catalyst (S77): btn1 = "Exhaust" -> {exhaust=true}, btn2 = "Decline" /
    -- "Cancel cast" -> {exhaust=false}. Table envelopes for the soul_sacrifice
    -- reason; the engine tests the FIELD (`choice.exhaust == true`).
    catalyst = { { exhaust = true }, { exhaust = false } },
    -- optional_discard (S204): btn1 = "Decline" / "Cancel cast" -> "decline";
    -- the discard itself is a card-pick slot click resolving { card_name = ... }
    -- via CARD_PICK_TYPES (the andravons_protection shape).
    optional_discard = { "decline" },
    -- mystic_reverberation (S73): OPTIONAL ("you may repeat"), so btn1 is a
    -- real Decline -> "decline" (the dreadful_command shape). The unit pick is
    -- a card-pick slot click ({ card_name = <unit id> }); the engine treats
    -- anything else -- junk, nil, a uid not in its entries -- as a decline.
    mystic_reverberation = { "decline" },
    -- necrophage (S74): OPTIONAL ("you may banish"), so btn1 is a real Decline
    -- -> "decline". The pick is a card-pick slot click ({ card_name =
    -- "<owner>|<card name>" }); anything else is a decline.
    necrophage = { "decline" },
    -- penance (S76): OPTIONAL ("you may deal"), so btn1 is a real Decline ->
    -- "decline" (0). The amount is a card-pick slot click ({ card_name =
    -- "1" | "2" }); Combat.offer_penance reads it with tonumber and treats
    -- anything else -- this bare string included -- as 0.
    penance = { "decline" },
    -- sentinel (S77): btn1 = "Charge" -> {charge=true}, btn2 = "Decline" ->
    -- {charge=false}. TABLE envelopes (the soul_sacrifice reason); the engine
    -- tests the FIELD (`choice.charge == true`).
    sentinel = { { charge = true }, { charge = false } },
    -- unleash (S77): OPTIONAL, btn1 is a real Decline. The target pick is a
    -- card-pick slot click ({ card_name = <enemy unit id> }) -- picking IS the
    -- "yes"; anything not on offer declines.
    unleash = { "decline" },
    -- command_beast (S77): OPTIONAL, btn1 is a real Decline. The Beast pick is
    -- a card-pick slot click ({ card_name = <ally unit id> }); the move itself
    -- is the EXISTING action_granted_move drag.
    command_beast = { "decline" },
    -- convoke_fallen (S77): OPTIONAL ("you may search"), so btn1 is a real
    -- Decline -> "decline" (no search, no shuffle). The pick is a card-pick slot
    -- click ({ card_name = <card name> }); anything else is a decline.
    convoke_fallen = { "decline" },
    -- S78 (pack_spells_b.lua). The OPTIONAL picks -- salvage_pick ("you may
    -- return"), demand_confession_reveal ("reveal ... if you do"),
    -- demand_confession_answer ("may reveal"; btn1 reads "Don't reveal") --
    -- carry a real Decline -> "decline". The MANDATORY picks --
    -- demand_confession_discard ("choose a card for them to discard"),
    -- triumvirate_refresh ("refresh an ally") -- carry the essence_burst
    -- fallback { auto = true }: no card_name, so the engine takes the first
    -- sorted option. Every pick is a card-pick slot click ({ card_name = ... }).
    salvage_pick = { "decline" },
    demand_confession_reveal = { "decline" },
    demand_confession_answer = { "decline" },
    demand_confession_discard = { { auto = true } },
    -- S79 F1 (EB-a): Enforce Balance's discard at the OPPONENT's seat --
    -- mandatory, so btn1 "Auto" is the take-the-first fallback.
    enforce_balance_discard = { { auto = true } },
    triumvirate_refresh = { { auto = true } },
    -- choice_of_malady (S78): btn1 = "Exhaust" -> {exhaust=true}, btn2 =
    -- "Don't" -> {exhaust=false}. TABLE envelopes (the soul_sacrifice reason);
    -- the engine tests the FIELD (`choice.exhaust == true`).
    choice_of_malady = { { exhaust = true }, { exhaust = false } },
    -- ⚠️ S31 (row count updated S34): all four list-slot rows below --
    -- mode, item, card_name and number -- stay, but the BUTTON is not
    -- always painted.
    -- A raise whose context carries `mandatory` suppresses btn1 (see
    -- _show_pick_prompt) because the answer is compelled -- so the row below is
    -- what a NORMAL raise resolves with, and what the empty-panel fault repaint
    -- falls back to. The row must not be deleted for the mandatory case: the
    -- engine's re-raise (Phases._prompt_spell_slot_choice) is what enforces
    -- "must choose", not the absence of an entry here, and a missing row would
    -- also strand the fault repaint with a dead button.
    action_select_spell_slot_mode = { "decline" },
    action_select_spell_slot_item = { "decline" },
    -- action_select_spell_slot_card_name (S31): btn1 = "Cancel" → "decline",
    -- the bare string the three card-pick siblings above use. The NAME itself
    -- arrives from a card-pick slot click ({ card_name = ... } via
    -- CARD_PICK_TYPES); Phases._prompt_spell_slot_choice reads choice.card_name
    -- and indexing a string returns nil rather than throwing, so this string
    -- cleanly takes the cancel path and unwinds the whole walk with nothing
    -- spent. Omitting the row would leave the panel with NO exit -- both HUD
    -- buttons dead, and only a slot click able to answer.
    action_select_spell_slot_card_name = { "decline" },
    -- action_select_spell_slot_number (S34 Stage G): btn1 = "Cancel" →
    -- "decline", byte-identical to the mode row above -- the AMOUNT itself
    -- arrives from a card-pick slot click ({ card_name = <the number> } via
    -- CARD_PICK_TYPES; the panel's envelope key is card_name whatever the
    -- semantic). Phases._prompt_spell_slot_choice reads choice.card_name, and
    -- indexing a string returns nil, so this string cleanly takes the cancel
    -- path. Omitting the row would leave the panel with NO exit.
    action_select_spell_slot_number = { "decline" },
    -- action_select_spell_slot_position (S34): btn1 = "Cancel" → "cancel",
    -- the bare string the skill sibling action_select_skill_position uses.
    -- The destination itself resolves via a standee drop (main.lua's drop
    -- door), never a HUD button; the walk's callback treats anything without
    -- a .destination -- including this string -- as a decline and unwinds
    -- (or, on a compelled slot, re-raises) with nothing spent. Omitting the
    -- row would leave the prompt with NO exit: no panel is involved, so the
    -- Cancel is the only HUD control this type ever paints.
    action_select_spell_slot_position = { "cancel" },
    -- warding_insight: btn1 = "Bottom" → {place="bottom"}, btn2 = "Keep on
    -- top" → {place="top"}. Same shape as deaths_whisper.
    warding_insight = { { place = "bottom" }, { place = "top" } },
    -- molechs_augury: btn1 = "Discard" → {place="discard"}, btn2 = "Keep on
    -- top" → {place="top"}. NOTE: this prompt is currently UNREACHABLE in a
    -- real game -- its only emitter has no callers. See the boxed blocker on
    -- UI_Decision._show_molechs_augury.
    molechs_augury = { { place = "discard" }, { place = "top" } },
    -- chaotic_impulse: btn1 = "Play" → {play=true}, btn2 = "Keep on top" (S131; was "Discard") →
    -- {play=false}. A targeted free spell collects its targets from the
    -- EXISTING action_select_spell_target picker, which the engine callback
    -- opens itself -- no targets ride on this envelope.
    chaotic_impulse = { { play = true }, { play = false } },
    -- arks_vision (S135): OPTIONAL ("you may reveal one of them"), so btn1 is
    -- a real Decline -> "decline". The pick is a card-pick slot click
    -- ({ card_name = "<index of the looked-at card>" }); anything else declines.
    arks_vision = { "decline" },
    -- ability_choice (S200): the options are card-pick slots ({ card_name =
    -- <key> }). btn1 paints only on the empty-panel fault exit, and answers
    -- { auto = true } -- the engine's fallback answer (the prompt's `default`,
    -- else its decline option, else the first: Templates.ability_choice_fallback);
    -- never refused, never a freeze.
    ability_choice = { { auto = true } },
    -- soul_tethering (3 chained steps, one type each): btn1 = "Decline" →
    -- "decline" at every step. Each step's pick comes from a card-pick slot
    -- click; the ally step carries unit ids in `name`, the skill step skill
    -- names. Declining at ANY step chains back through the engine's single
    -- `resume`, so the activation prompt is re-raised exactly once.
    soul_tethering = { "decline" },
    soul_tethering_ally = { "decline" },
    soul_tethering_skill = { "decline" },
    -- ---------------------------------------------------------------
    -- cleave_attack (TODO 6): btn1 = "Decline" → "decline" (a non-table choice
    -- that Phases._drain_cleave_attacks treats as "drop the grant"). The target
    -- itself comes from a red Target-button click (onUnitTargetClick), not here.
    cleave_attack = { "decline" },
    -- Phase 2H-49: swift_reaction. Slot clicks come from
    -- onSwiftReactionBtnNClick. The Pass button (btn2) is handled
    -- specially in onDecisionBtn2 — it resolves with nil so the engine
    -- callback's `if not choice then deliver({responded=false})` path
    -- fires. The placeholder here keeps btn2's label visible.
    swift_reaction = { nil, "pass" },
    -- S79 (R-28): the quiet-point window. btn2 resolves the string "pass",
    -- which the window's callback reads as a Pass (any answer naming no
    -- offered card is one), so it needs no onDecisionBtn2 special case.
    proactive_swift_window = { nil, "pass" },
    -- Phase 2H-51 granted free-action prompts. Target/destination come from a
    -- Target-button click (attack) or a standee drag (move/ap-move); btn1 is
    -- the decline/end affordance, routed through here. ap_choose's "end_granted"
    -- ends the sub-activation early with budget left.
    action_granted_attack_target = { "decline" },
    action_granted_move = { "decline" },
    action_granted_ap_choose = { "end_granted" },
    -- S151: btn1 = Cancel -> back to the granted charge mode, nothing spent
    -- (in a charge / shift mode onDecisionBtn1 answers Back instead of End).
    action_granted_charge_pick = { "cancel" },
    -- Phase 2H-53: skill-target picker inside the granted-AP sub-activation.
    -- btn1 = Cancel re-prompts the sub-activation with no AP spent.
    -- btn1 = "cancel" for single-select; multi-target (Onslaught/Sweep) shows
    -- btn1 = "Done" (special-cased in onDecisionBtn1) + btn2 = "Cancel".
    action_granted_ap_skill_target = { "cancel", "cancel" },
    -- Phase 2H-52 Battle Cry attack-OR-move choice: click a Target (attack) or
    -- drag the ally (move); btn1 = Decline routes through here.
    action_granted_choose = { "decline" },
}

-- ============================================================
-- Bid confirmation (pre-resolve dialog)
-- ============================================================

-- Module-local state for the post-drop "confirm this bid?" step. Stored
-- outside the pending-decision slot so the underlying bid prompt can be
-- restored if the player rejects the card and wants to play another.
local _bid_confirm = nil

---Show a confirmation prompt after a card lands in the bid zone. The player
---can Confirm (resolve the original bid decision with card_name) or Return
---(undo the physical drop and re-show the original bid prompt).
---@param player_key string
---@param card_name string
---@param card_obj userdata TTS card object sitting in the bid zone
function UI_Decision.show_bid_confirm(player_key, card_name, card_obj)
    _bid_confirm = {
        player_key = player_key,
        card_name = card_name,
        card_obj = card_obj,
    }
    -- Task B4: bypasses UI_Decision.show(), so the owner must be set here.
    _current_prompt_owner = player_key
    _show_hud_prompt("BID: " .. card_name .. " — confirm this bid?", "Confirm", "Return to Hand")
end

---True when the bid-confirm dialog is currently on screen.
---@return boolean
function UI_Decision.is_bid_confirm_active()
    return _bid_confirm ~= nil
end

---S277: the card object the bid-confirm dialog is about, or nil when the
---dialog is not up.
---@return userdata|nil
function UI_Decision.bid_confirm_card()
    return _bid_confirm and _bid_confirm.card_obj or nil
end

---Resolve the bid-confirm dialog. On "confirm", forwards card_name into the
---original bid decision. On anything else, returns the card to hand and
---re-shows the original bid prompt.
---@param choice string "confirm" or "cancel"
function UI_Decision.resolve_bid_confirm(choice)
    local s = _bid_confirm
    if not s then
        return
    end
    _bid_confirm = nil
    if choice == "confirm" then
        -- Flip the card face-down if the player dropped it face-up.
        -- Doing it here (after the drop has settled) avoids fighting TTS's
        -- own orientation pass that reverts setRotation while a card is held.
        if s.card_obj and s.card_obj.getRotation then
            pcall(function()
                local r = s.card_obj.getRotation()
                local z = r and (r.z or r[3] or 0) or 0
                if z < 90 or z > 270 then
                    s.card_obj.setRotation({ x = 0, y = r and (r.y or r[2]) or 0, z = 180 })
                end
            end)
        end
        UI_Decision.resolve(s.card_name)
        return
    end
    if Bridge then
        Bridge.return_bid_card_to_hand(s.player_key, s.card_obj)
        Bridge.highlight_bid_zone(s.player_key, true)
    end
    local d = State.pending_decision
    if d then
        UI_Decision.show(d)
    end
end

-- ============================================================
-- Deploy confirmation (pre-resolve dialog)
-- ============================================================

-- Deploy confirm mirrors the bid_confirm pattern: drop the card anywhere,
-- then explicitly Confirm to pay echo and deploy, or Return to hand.
local _deploy_confirm = nil

---Show a confirmation prompt after a unit/seeker card is dropped during the
---Deploy phase. The card position is captured as the unit's initial position.
---@param player_key string
---@param card_name string
---@param card_obj userdata TTS card object where it was dropped
---@param position table {x, y, z}
function UI_Decision.show_deploy_confirm(player_key, card_name, card_obj, position)
    _deploy_confirm = {
        player_key = player_key,
        card_name = card_name,
        card_obj = card_obj,
        position = position,
    }
    -- Task B4: bypasses UI_Decision.show(), so the owner must be set here.
    _current_prompt_owner = player_key
    -- Use the effective cost (Undertaker discount etc.) so the panel matches
    -- what stage_unit/deploy_unit actually charge — not the base CARD_DB cost.
    local cost = (Bridge and Bridge.effective_unit_cost and Bridge.effective_unit_cost(player_key, card_name))
        or (CARD_DB and CARD_DB[card_name] and CARD_DB[card_name].echo_cost)
        or 0
    _show_hud_prompt(
        "DEPLOY: " .. card_name .. " (cost " .. cost .. ") — confirm deployment?",
        "Deploy",
        "Return to Hand"
    )
end

---@return boolean
function UI_Decision.is_deploy_confirm_active()
    return _deploy_confirm ~= nil
end

-- Place-confirm: between dropping a standee in the placing sub-phase and
-- finalizing the unit's position, the player may reposition the standee
-- freely. Confirm reads the standee's CURRENT position at click time, so
-- intermediate drops don't matter and don't update internal state.
local _place_confirm = nil

---@return table|nil { player_key, staged_idx, card_name, standee_guid, standee_obj }
function UI_Decision.get_place_confirm()
    return _place_confirm
end

---@return boolean
function UI_Decision.is_place_confirm_active()
    return _place_confirm ~= nil
end

---Begin place-confirm for a dropped standee. Shows the HUD prompt and
---records which standee is being placed so the global snap-back gate in
---main.lua's onObjectDrop knows to permit re-drops of THIS standee.
---@param player_key string
---@param staged_idx integer
---@param card_name string
---@param standee_obj userdata
function UI_Decision.show_place_confirm(player_key, staged_idx, card_name, standee_obj)
    local guid = nil
    pcall(function()
        guid = standee_obj.getGUID()
    end)
    _place_confirm = {
        player_key = player_key,
        staged_idx = staged_idx,
        card_name = card_name,
        standee_guid = guid,
        standee_obj = standee_obj,
    }
    -- Task B4: bypasses UI_Decision.show(), so the owner must be set here.
    _current_prompt_owner = player_key
    _show_hud_prompt(
        "PLACING " .. card_name .. " — drag the standee to fine-tune. Confirm when ready.",
        "Confirm Placement",
        "Cancel"
    )
end

---Resolve the place-confirm dialog. Confirm reads the standee's current
---position (so user repositioning since the initial drop is honored) and
---forwards into the pending deploy_place decision. Cancel re-shows the
---deploy_place prompt without consuming the staged entry; the player can
---try again with the same or a different standee.
---@param choice string "confirm" or "cancel"
function UI_Decision.resolve_place_confirm(choice)
    local s = _place_confirm
    if not s then
        return
    end
    if choice == "confirm" then
        local pos = nil
        pcall(function()
            pos = s.standee_obj.getPosition()
        end)
        local pos_table = pos and { pos.x or pos[1] or 0, pos.y or pos[2] or 1, pos.z or pos[3] or 0 } or { 0, 1, 0 }

        -- Clamp small overshoots before validating. Zone-arc / battlefield
        -- edge clamp first, then any residual base-overlap.
        if Bridge and Bridge.clamp_to_deployment_zone then
            local clamped, did = Bridge.clamp_to_deployment_zone(s.player_key, pos_table, s.standee_obj)
            if clamped and did then
                pos_table = clamped
                if printToAll then
                    printToAll("Placement clamped into deployment zone", { r = 0.7, g = 0.9, b = 1 })
                end
            end
        end
        -- S61 (CA-1): in round 2+ a reinforcement may sit anywhere on the
        -- board, so the arc clamp above gives up (nil) away from the seat's
        -- corner and throws its edge pull away with it. Pull the base onto
        -- the battlefield the way the three action doors do; a deeper
        -- overhang is left for Movement.validate_reinforcement to refuse.
        if (State.round or 1) >= 2 and Movement and Movement.clamp_base_to_bounds then
            -- The staged unit has no State.units entry yet: the ONE accessor
            -- (G27) takes a guid-bearing table and reads the standee's base.
            local radius = (Movement.base_radius_of and Movement.base_radius_of({ guid = s.standee_guid })) or 0.75
            local pulled, did = Movement.clamp_base_to_bounds(pos_table, radius, Config.PLACEMENT_AUTOCORRECT_TOLERANCE)
            if did and pulled then
                pos_table = pulled
                if printToAll then
                    printToAll("Placement pulled onto the battlefield", { r = 0.7, g = 0.9, b = 1 })
                end
            end
        end
        if Bridge and Bridge.clamp_to_no_overlap then
            local clamped, did = Bridge.clamp_to_no_overlap(pos_table, s.standee_obj)
            if clamped and did then
                pos_table = clamped
                if printToAll then
                    printToAll("Placement nudged to avoid base overlap", { r = 0.7, g = 0.9, b = 1 })
                end
            end
        end

        -- If either clamp ran, physically move the standee to match.
        if s.standee_obj and s.standee_obj.setPositionSmooth then
            pcall(function()
                s.standee_obj.setPositionSmooth({ pos_table[1], pos_table[2], pos_table[3] })
            end)
        end

        -- Pre-validate the position. If invalid, keep the dialog open so the
        -- player can reposition the standee and click Confirm again — don't
        -- consume the staged entry on a bad placement.
        if Bridge and Bridge.validate_placement then
            local ok, reason = Bridge.validate_placement(s.player_key, pos_table, s.standee_obj)
            if not ok then
                if printToAll then
                    printToAll(
                        "Cannot place " .. s.card_name .. ": " .. (reason or "invalid position"),
                        { r = 1, g = 0.5, b = 0.5 }
                    )
                end
                return
            end
        end
        _place_confirm = nil
        UI_Decision.resolve({ staged_idx = s.staged_idx, position = pos_table, standee_obj = s.standee_obj })
        return
    end
    _place_confirm = nil
    local d = State.pending_decision
    if d then
        UI_Decision.show(d)
    end
end

-- Phase 2H-45: equip-confirm dialog. Surfaces between picking a target
-- unit and committing the equip so the player can review the echo cost
-- before paying. Mirrors deploy_confirm: Confirm forwards the choice
-- back into the active deploy_equip_target decision; Cancel re-prompts.
local _equip_confirm = nil

---Show a confirmation prompt after a target unit is clicked during the
---deploy item-equip sub-phase. Records the item / target / card_obj so
---resolve_equip_confirm can forward them into the pending decision.
---@param player_key string
---@param item_name string Attachment card name
---@param target_id string
---@param card_obj userdata|nil
function UI_Decision.show_equip_confirm(player_key, item_name, target_id, card_obj)
    _equip_confirm = {
        player_key = player_key,
        item_name = item_name,
        target_id = target_id,
        card_obj = card_obj,
    }
    -- Task B4: bypasses UI_Decision.show(), so the owner must be set here.
    _current_prompt_owner = player_key
    local cost = (CARD_DB and CARD_DB[item_name] and CARD_DB[item_name].echo_cost) or 0
    local target = State.units and State.units[target_id]
    local target_label = (target and target.card_name) or target_id or "?"
    _show_hud_prompt(
        "EQUIP: " .. item_name .. " (cost " .. cost .. ") onto " .. target_label .. " — confirm?",
        "Equip",
        "Cancel"
    )
end

---@return boolean
function UI_Decision.is_equip_confirm_active()
    return _equip_confirm ~= nil
end

---Resolve the equip-confirm dialog. Confirm forwards the equip into the
---active deploy_equip_target decision (with confirmed=true so the engine
---skips the second show_equip_confirm round-trip). Cancel re-shows the
---picker without consuming echo.
---@param choice string "confirm" or "cancel"
function UI_Decision.resolve_equip_confirm(choice)
    local s = _equip_confirm
    if not s then
        return
    end
    _equip_confirm = nil
    if choice == "confirm" then
        -- S193 (online fix 2.1): the attachment becomes public on its bearer.
        -- Bridge.reveal_card is a no-op in hot seat for a card it never hid;
        -- pcall'd so a stubbed Bridge or a stale handle never breaks a confirm.
        if s.card_obj and Bridge and Bridge.reveal_card then
            pcall(Bridge.reveal_card, s.card_obj)
        end
        UI_Decision.resolve({
            target_id = s.target_id,
            card_name = s.item_name,
            card_obj = s.card_obj,
            confirmed = true,
        })
        return
    end
    UI_Decision.resolve("cancel")
end

---Resolve the deploy-confirm dialog. On "confirm", forwards card/position into
---the pending deploy_select decision. On anything else, returns the card to
---hand and re-shows the deploy prompt.
---@param choice string "confirm" or "cancel"
function UI_Decision.resolve_deploy_confirm(choice)
    local s = _deploy_confirm
    if not s then
        return
    end
    _deploy_confirm = nil
    -- S193 (online fix 2.1): both branches end the hide -- a confirmed unit
    -- is public on the table, a returned one is home in its hand.
    if s.card_obj and Bridge and Bridge.reveal_card then
        pcall(Bridge.reveal_card, s.card_obj)
    end
    if choice == "confirm" then
        UI_Decision.resolve({
            card_name = s.card_name,
            position = s.position,
            card_obj = s.card_obj,
        })
        return
    end
    -- Return: route based on card type. Seekers go back to their zone
    -- slot (single home position); units return to the hand zone.
    local card_data = CARD_DB and CARD_DB[s.card_name]
    if card_data and card_data.card_type == "seeker" and Bridge and Bridge.move_card_to_seeker_zone then
        local guid = nil
        if s.card_obj then
            local ok_g, g = pcall(function()
                return s.card_obj.getGUID()
            end)
            if ok_g and type(g) == "string" then
                guid = g
            end
        end
        if guid then
            Bridge.move_card_to_seeker_zone(s.player_key, guid)
        end
    elseif Bridge and Bridge.return_bid_card_to_hand then
        Bridge.return_bid_card_to_hand(s.player_key, s.card_obj)
    end
    local d = State.pending_decision
    if d then
        UI_Decision.show(d)
    end
end

---Drop any confirm dialog still latched open, without resolving it.
---
---The four `_*_confirm` upvalues are set when a confirm dialog is raised and
---nilled when it is answered -- so a game abandoned mid-dialog leaves one set
---for the life of the VM, and `is_bid_confirm_active()` / `is_deploy_confirm_
---active()` / `is_place_confirm_active()` / `is_equip_confirm_active()` are read
---as ROUTING GATES by the drop handlers in main.lua. A stale `true` sends the
---NEXT game's first card drop into a confirm belonging to a card that is not on
---the table any more.
---
---Deliberately NOT `resolve_*_confirm(...)`: those commit or cancel a decision
---in a game that no longer exists. This forgets the dialog; `UI_Decision.hide()`
---(called beside it by `Setup.reset_for_new_game`) takes the panel down.
function UI_Decision.reset_pending_confirms()
    _bid_confirm = nil
    _deploy_confirm = nil
    _place_confirm = nil
    _equip_confirm = nil
end

-- ============================================================
-- Type-specific handlers
-- ============================================================

---Show the post-seeker-confirm prompt. Surfaces in the action prompt panel
---during current_phase == "setup" once decks are unpacked.
---
---S25 Stage B (D1) changed what this button does, and the text had to follow.
---It boots Setup.commit_start_game -> Phases.start_game, and under the
---reordered setup that reaches Placement.activate, whose FIRST act is the D2
---terrain-order d20 roll-off (placement.lua:1052). Terrain and husk placement
---follow; the mulligan and the setup bid are several steps further on. The old
---wording ("...to begin mulligan and bid") was the first sentence a player read
---about the new sequence, it named the wrong step, and the roll-off prompt then
---arrived unannounced.
---
---"this HUD button" is deliberate. The seeker panel's green START GAME
---(setup.lua's `seekerConfirm`) is a DIFFERENT button that starts the physical
---unpack, and the two read identically out loud -- see
---docs/architecture/game_sequence.md §1, "Two traps in the above". The panel is
---already hidden by the time this prompt renders, so they are never on screen
---together; the ambiguity is in what someone is TOLD to press, and naming the
---surface removes it. The label itself stays "Start the Game" because
---phases.lua's and setup.lua's retry messages both quote that exact string.
function UI_Decision._show_setup_ready(_d)
    -- S351: in the Decks screen's flow (lua/decks_ui.lua) the big START THE GAME button on the Decks panel answers
    -- this decision; the HUD is not shown yet, and its small prompt is not painted.
    -- S351 fix round (U26): when the panel cannot show Start (the loading failsafe took it down before the decks
    -- landed), the HUD's own prompt below answers the decision instead, so a late completion still starts the game.
    local decks = rawget(_G, "DecksUI")
    if State.decks_stage == "loading" and type(decks) == "table" and decks.show_start and decks.show_start() then
        UI.setAttribute("enginePrompt", "active", "false")
        return
    end
    -- N3: the HUD's Start (the failsafe's way on) waits for the connector to take the Hard style as the panel's does
    -- (DecksUI.style_holds_start, at most DecksUI.STYLE_WAIT_S): no button meanwhile; the wait paints this again
    if type(decks) == "table" and decks.style_holds_start and decks.style_holds_start() then
        if decks._wait_style then
            pcall(decks._wait_style)
        end
        if decks.style_holds_start() then
            _show_hud_prompt("SETUP READY — Decks loaded. Waiting for the connector to take the style...", nil, nil)
            return
        end
    end
    -- 2026-12-23: in an agent game whose connector has the game plan on, Start opens the agent's planning step
    -- first (AgentLink.planning_wanted); every other game reads as before
    local link = rawget(_G, "AgentLink")
    if type(link) == "table" and link.planning_wanted and link.planning_wanted() then
        local p2 = State.players and State.players.player2
        _show_hud_prompt(
            "SETUP READY — Decks loaded. Start the Game: "
                .. ((p2 and p2.color) or "Blue")
                .. " (Agent) prepares its setup plan first, then you roll for terrain order.",
            "Start the Game",
            nil
        )
        return
    end
    _show_hud_prompt(
        "SETUP READY — Decks loaded. Start the Game (this HUD button) rolls for terrain order, then "
            .. "terrain and husk placement. Mulligan and the setup bid come after.",
        "Start the Game",
        nil
    )
end

---2026-12-23: the agent's planning step (agent_link.lua AL.begin_planning). The
---seat is the agent's, so _show_hud_prompt paints its line (the heading over the
---narration, AgentLink.thinking_text) and no button; the human has nothing to
---click until the step ends.
function UI_Decision._show_agent_plan(d)
    _show_hud_prompt(UI_Decision.bot_thinking_text(d.player_key), nil, nil)
end

function UI_Decision._show_mulligan(d)
    local hand = d.context.hand or State.players[d.player_key].hand
    local count = d.context.mulligan_count or 0
    local text = "MULLIGAN — Your hand ("
        .. #hand
        .. " cards). Mulligans used: "
        .. count
        .. "/"
        .. Config.MAX_MULLIGANS
    _show_hud_prompt(text, "Keep Hand", "Mulligan")
end

function UI_Decision._show_setup_bid(d)
    -- Hot-seat auto-switches the seat before this prompt renders, so the
    -- dedicated player-2 handoff overlay is no longer needed.
    UI_Decision._show_setup_bid_cards(d)
end

-- S193 (6.1): the bid prompts name the drop target. Nothing said where the bid
-- card goes, and a drop off the zone was ignored in silence. Each fits two
-- lines of its prompt box (spec/s193_waiting_panel_spec.lua measures them).
-- The holder line keeps "face-down" (D12: a holder shown no card must be told
-- the absence is on purpose).
UI_Decision.BID_TEXTS = {
    setup = "SETUP BID — Drag a card from your hand into the gold square in the middle of the battlefield",
    challenger = "Drag a card into the gold square in the middle of the battlefield, or pass",
    -- 2 lines at 426px, L2 413.2px: the tightest of the three.
    holder = "INITIATIVE DEFENSE — Their bid is face-down. Drag a card into the gold square in the middle "
        .. "of the battlefield to bid blind, or forfeit",
}

function UI_Decision._show_setup_bid_cards(d)
    -- S193 (6.1): say WHERE: the bid zone is the gold square mid-battlefield.
    _show_hud_prompt(UI_Decision.BID_TEXTS.setup, nil, nil)
    if Bridge then
        Bridge.highlight_bid_zone(d.player_key, true)
    end
end

function UI_Decision._show_setup_bid_choice(_d)
    _show_hud_prompt("BID WINNER — You won the bid! Choose your reward:", "Deployment Zone", "Initiative")
end

-- Human-readable labels for die_roll context.reason values. Anything not
-- listed falls back to the reason key with underscores → spaces and
-- upper-cased (so "wild_strike" shows as "WILD STRIKE"). Entries here
-- override that default for reasons that don't round-trip cleanly.
local DIE_ROLL_LABELS = {
    attack = "ATTACK",
    retaliation = "RETALIATION",
    free_hit = "FREE HIT",
    charge = "CHARGE ATTACK",
    granted_attack = "GRANTED ATTACK",
    fang_of_the_damned = "FANG OF THE DAMNED — ATTACK",
    setup_bid = "BID ROLL",
}

function UI_Decision._show_die_roll(d)
    local ctx = d.context or {}
    local reason = ctx.reason
    local function _default_label(r)
        return r and r:gsub("_", " "):upper() or nil
    end
    local label = (reason and (DIE_ROLL_LABELS[reason] or _default_label(reason))) or "ROLL"
    local color = (State.players[d.player_key] and State.players[d.player_key].color) or d.player_key
    local suffix = ""
    if ctx.attacker_card and ctx.target_card then
        suffix = " (" .. ctx.attacker_card .. " → " .. ctx.target_card .. ")"
    elseif ctx.attacker_card then
        suffix = " (" .. ctx.attacker_card .. ")"
    end
    -- S193 (6.12): online this prompt is owned (UI_Decision.show), so the badge
    -- names the seat and the sentence does not (C#7).
    local who = color .. ": "
    if UI_Decision._roll_prompt_owned(d.player_key) then
        who = ""
    end
    _show_hud_prompt(label .. " — " .. who .. "roll your d20" .. suffix, nil, nil)
    if Combat and Combat.await_player_roll then
        -- S34 fix round [4] -- THE WAITER ANSWERS ONLY THE DECISION IT WAS
        -- ARMED FOR. A die_roll resolved by a driver (exec, replay, an auto
        -- resolver) leaves this seat's one-shot waiter armed forever; the old
        -- guard checked only `pending.type == "die_roll"`, so when that
        -- tint's d20 later settled, the stale waiter answered the NEXT
        -- die_roll of ANY seat or purpose -- including Fortune's Favor's
        -- mid-walk responder roll, cross-seat. Identity against the captured
        -- decision table, not type/seat: two decisions of the same type and
        -- seat are still different questions. (Combat.reset clears the
        -- waiter registry besides.)
        Combat.await_player_roll(d.player_key, function(value)
            if State.pending_decision == d then
                State.resolve_decision(value)
            end
        end)
    end
end

-- What each labelled roll-off decides, keyed by the `label` that
-- `Bidding.roll_off` plumbs through `context.label`. Unlabelled roll-offs are
-- the original setup-bid tiebreak and keep their "TIEBREAK" wording. Anything
-- labelled but unlisted still gets told the rule that always applies.
local ROLL_OFF_STAKES = {
    ["TERRAIN ORDER"] = "Highest roll places terrain first.",
}

function UI_Decision._show_setup_bid_tiebreak_roll(d)
    local ctx = d.context or {}
    local who = ctx.roll_for or d.player_key
    local color = (State.players[who] and State.players[who].color) or who
    -- S25 Stage B reused this decision type for the D2 terrain-order roll
    -- (game_rules.md:73, :713) rather than minting a new type. Under the
    -- reordered setup that roll is the FIRST prompt of the game — before any
    -- bid exists — so an unconditional "TIEBREAK" would be telling the player
    -- they are breaking a tie that has not happened yet.
    local label = ctx.label
    -- S193 (6.12): owned online, so the badge names the seat (C#7).
    local seat_part = color .. ": "
    if UI_Decision._roll_prompt_owned(who) then
        seat_part = ""
    end
    local text = (label or "TIEBREAK") .. " — " .. seat_part .. "roll your d20."
    if label then
        text = text .. " " .. (ROLL_OFF_STAKES[label] or "Highest roll wins.")
    end
    _show_hud_prompt(text, nil, nil)
    -- S99 F5: the turn strip follows this prompt's seat (UI_Engine.update).
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
    -- Detect the physical roll: Combat.await_player_roll waits for
    -- die.resting to flip false→true, then resolves the decision with the
    -- captured value. No button — the roll itself is the input.
    if Combat and Combat.await_player_roll then
        Combat.await_player_roll(who, function(value)
            -- Guard: the pending decision may have changed if something
            -- unexpected resolved it first. Only resolve if still ours.
            local pending = State.pending_decision
            if pending and pending.type == "setup_bid_tiebreak_roll" then
                State.resolve_decision(value)
            end
        end)
    end
end

-- ============================================================
-- C#7 (user ruling, 2026-08-14): THE SEAT IS NAMED ONCE, BY THE BADGE.
--
-- Every builder from here down used to bake a seat into its own sentence --
-- "DEPLOY (P1 STAGING)", "ACTION — Player 1: ...", "RELIC CLAIM — Player 2:
-- ..." -- which predates the seat badge. The badge (enginePromptOwner) now
-- paints "P1 Red" / "P2 Blue" immediately to the LEFT of this text on every
-- owned prompt, so the panel read "P1 Red | ... Player 1 ...". A screenshot
-- pass on 2026-08-13 filed the placement banner's version of this as a defect
-- before anyone went looking for it.
--
-- The strip is safe for these twelve because the badge names the SAME seat the
-- sentence did: _paint_seat_cue keys off _current_prompt_owner, which
-- UI_Decision.show sets to d.player_key -- and for the two turn-order prompts
-- the initiative holder IS d.player_key (phases.lua:4524, :533 both pass
-- `player_key = init_pk`).
--
-- 🔴 THREE PROMPTS DO NOT GET THIS TREATMENT, and they are the ones with no
-- badge: die_roll, setup_bid_tiebreak_roll and end_phase_claim_order are
-- forced owner-less in UI_Decision.show ("watch the physical d20 / negotiate
-- together" spectacles both players must see), so _paint_seat_cue takes its
-- clear branch and the sentence is the ONLY thing that says whose turn it is.
-- Stripping those would not be "say it once", it would be "say it never".
--
-- 🔴 _show_swift_reaction also keeps its seat name, for the opposite reason:
-- it names the CASTER while the badge names the RESPONDER. Two different seats
-- is the information.
--
-- BUTTON LABELS are likewise untouched ("P2 deploys first", "Defer: P2 first",
-- "P2 claims first"): they name the OTHER seat, which no badge ever shows.
--
-- Pinned by ui_spec's "owned prompts name the seat once" sweep, which renders
-- each builder from BOTH seats and demands byte-identical text -- a bound no
-- spelling of the seat can satisfy -- plus the badge still differing.
-- ============================================================

---`_d` is unused now that C#7 took the seat out of the sentence, but the
---parameter stays: UI_Decision.show calls every handler as `handler(d)`.
---@param _d table
function UI_Decision._show_deployment_zone_choice(_d)
    -- Spawn the 4 corner-buttons just-in-time. _route_deployment_zone_click
    -- (setup.lua) restricts clicks to the decision's player_key and
    -- clearButtons on resolution, so the buttons go away after the choice.
    if Setup and Setup.create_deployment_buttons then
        Setup.create_deployment_buttons()
    end
    _show_hud_prompt("DEPLOYMENT ZONE — click a corner of the battlefield to pick your zone.", nil, nil)
end

---S51 CA-36: the challenger decides against a holder, so the sentence names
---them. The holder is the OTHER seat (d.player_key is the challenger), which
---the badge never shows -- so naming it is not a C#7 double-name. Read from
---the bid's own context (bidding.lua passes `holder`), else State.initiative.
---@param d table
function UI_Decision._show_initiative_bid_challenger(d)
    local holder = (d.context and d.context.holder) or State.initiative or "player1"
    local holder_num = holder == "player2" and "2" or "1"
    _show_hud_prompt(
        "INITIATIVE BID — P" .. holder_num .. " holds initiative. " .. UI_Decision.BID_TEXTS.challenger,
        "Pass",
        nil
    )
    if Bridge then
        Bridge.highlight_bid_zone(d.player_key, true)
    end
end

---S25 Stage C (D12). This prompt used to print the challenger's card NAME,
---read from `d.context.challenger_card`. That was an unconditional breach of
---`game_rules.md:102` and `:117` -- "place one card face-down. Reveal
---simultaneously" -- and strictly worse than a face-up card on the table,
---because a player can decline to look at the table but not at their own
---prompt. The field is gone from the decision context at source
---(`bidding.lua`), and nothing is read here even if a caller supplies one.
---
---The replacement wording says the bid is face-down ON PURPOSE: a holder who
---is simply shown no card reads the absence as a broken prompt and goes
---looking for the information, which is the same leak with extra steps.
---@param d table
function UI_Decision._show_initiative_bid_holder(d)
    _show_hud_prompt(UI_Decision.BID_TEXTS.holder, "Forfeit", nil)
    if Bridge then
        Bridge.highlight_bid_zone(d.player_key, true)
    end
end

function UI_Decision._show_deploy_select(d)
    local count = d.context and d.context.deployable and #d.context.deployable or 0
    local staged = d.context and d.context.staged or {}
    local echo = State.players[d.player_key] and State.players[d.player_key].echo or 0
    -- C#7: the seat token is gone, the sub-phase label is not. "STAGING" is
    -- what tells this DEPLOY prompt apart from EQUIP ITEMS and PLACING.
    local text = "DEPLOY (STAGING) — Drag a unit card to commit it ("
        .. count
        .. " deployable, "
        .. echo
        .. " echo, "
        .. #staged
        .. " staged)"
    -- Same handler emits "done_staging" either way; label communicates intent.
    local btn1_label = #staged > 0 and "Done Staging" or "Pass"
    _show_hud_prompt(text, btn1_label, nil)
end

-- Phase 2H-45: deploy item-equip sub-phase prompts. select shows the
-- "drop an attachment or click Done Equipping" affordance; target shows
-- the in-progress "click a friendly unit (or Cancel)" picker.
function UI_Decision._show_deploy_equip_select(d)
    local ctx = d.context or {}
    local echo = (State.players[d.player_key] and State.players[d.player_key].echo) or 0
    -- S25 Stage C (D7). CONDITIONAL: a swap needs two unengaged allies within
    -- 1" with something still swappable this phase, and offering the button
    -- when no such pair exists is the same dead UX the zero-attachments
    -- auto-skip in Phases._prompt_deploy_equip exists to avoid. `can_swap` is
    -- computed there, on the same pass that decides whether to prompt at all.
    --
    -- The TEXT is conditional on the same flag, and the arms are not
    -- variations on one sentence -- they describe different paths:
    --   * no swap: drop a card from hand, pay echo. The string that has
    --     shipped since 2H-45, less the C#7 seat token. The common case does
    --     not churn beyond that.
    --   * swap available: a second path exists that needs no card in hand at
    --     all, and the only thing offering it is a button. Stage C's review
    --     bet the button label alone would carry that; live (2026-08-09) it
    --     did not -- the user found the button and had to ask whether they
    --     were meant to press it, because the sentence beside it described
    --     only the drop path. So the swap arm names the button VERBATIM
    --     ("Swap Attachments") to tie sentence and control together.
    --
    -- C#3 (2026-08-14) makes it 2x2, on `ctx.has_attachment`. That flag has
    -- ridden on this decision since Phases._prompt_deploy_equip computed it
    -- for the auto-skip and had ZERO readers here, so both arms above were
    -- also shown to a player holding no attachment -- "Drop an attachment from
    -- your hand" as the only instruction on screen, to someone who has
    -- nothing to drop. The exits they DO have went unmentioned.
    --
    -- Not a corner case. The auto-skip fires only when there is neither an
    -- attachment NOR a swap (phases.lua:5377), so:
    --   * no attachment + swap is a NORMAL prompt: the player is being asked
    --     precisely because the swap exists.
    --   * no attachment + no swap arrives through `{ after_action = true }`,
    --     which every equip and swap exit passes (phases.lua:5410, :5835,
    --     :5839) -- i.e. it is what the player sees immediately after the
    --     equip that emptied their hand.
    -- A missing flag takes the empty-hand arm: the only producer always sets
    -- it, and the safe failure direction is naming a button that is on screen
    -- rather than demanding a card that may not be in hand.
    --
    -- WIDTH: the arms do NOT share a budget, because they do not render at the
    -- same width. enginePrompt is 680 wide, padding 6 => 668 content, with
    -- 8px HorizontalLayout spacing; a HorizontalLayout drops inactive children
    -- AND their gap. The seat badge (86) is always on here (every decision has
    -- a player_key), btn1 is always on (140), and btn2 (140) is on ONLY in the
    -- can_swap arms. So enginePromptText gets:
    --   no-swap arms: 668 - 86 - 140 - 2*8 = 426px
    --   swap arms:    668 - 86 - 140 - 140 - 3*8 = 278px
    -- Panel height 50 - 12 padding = 38px, i.e. two ~17px lines at fontSize 14.
    -- TTS Text neither shrinks nor ellipsizes -- line 3 just clips, in silence.
    --
    -- That 148px gap is why the S26 first attempt shipped broken: it was sized
    -- against a screenshot of the NO-SWAP arm fitting (evidence about the 426px
    -- layout) and budgeted in characters, so "+2 characters" hid a third line.
    -- At 278px its last line, "Attachments (16 echo)", clipped -- taking with it
    -- the verbatim button name the whole change existed to show.
    --
    -- The swap arms therefore drop two things rather than trimming words:
    --   * the equip clause ("to equip an ally") -- _show_deploy_equip_target
    --     spells out the equip the moment a card is actually dropped, and the
    --     no-swap arm still teaches it in full at 426px.
    --   * the echo readout -- engineP1Info/engineP2Info show "Echo: N"
    --     permanently, AND a swap costs nothing (phases.lua: "a swap is
    --     optional and costs nothing"), so it is doubly irrelevant on the very
    --     arm that cannot afford it.
    -- What survives is the G4 screaming name, the paths that are actually open
    -- to this player, and the button label VERBATIM so sentence and control
    -- read as one control.
    --
    -- Only ONE of the four interpolates anything at all (the echo count on the
    -- common arm); C#7 took `pnum` out of the other three, so their widths are
    -- literal constants that cannot drift with game state.
    --
    -- Budget in PIXELS, not characters, and at the arm's OWN box. ui_spec's
    -- assert_fits does exactly that -- it greedy-wraps each arm at its own
    -- width and fails with the clipped lines quoted.
    local text
    local btn2 = nil
    if ctx.can_swap then
        btn2 = "Swap Attachments"
        if ctx.has_attachment then
            -- 472.3px -> 2 lines at its 278px box (231.8 / 236.6), with about
            -- 41px -- ONE short word -- of slack before a third line. This is
            -- the TIGHTEST of the four. Probe: +1 word stays at 2 lines,
            -- +2 spills to 3.
            --
            -- The budget is L2's leftover (278 - 236.6 = 41.4) and ONLY that.
            -- L1's 46.2px of unused width is unreachable: greedy wrap walks
            -- the words left to right and breaks before the first one that
            -- would overflow, so text added to the end of this string lands on
            -- the LAST line and nothing already placed on L1 moves. Summing
            -- the two leftovers (or subtracting the string from 2*278) gives a
            -- capacity figure no string can actually claim -- an earlier
            -- version of this comment said 68px/~2 words on exactly that
            -- mistake, which is 65% more headroom than exists.
            --
            -- Dropping "P1 " (21.0px) in C#7 did NOT buy slack: the freed
            -- width pulled "an" back onto L1 instead, and L2 is unchanged at
            -- 236.6. Greedy wrap re-packs; it does not hand the leftover to
            -- the last line.
            text = "DEPLOY (EQUIP ITEMS) — Drop an attachment, or use Swap Attachments"
        else
            -- C#3. No card to drop, so the swap is the ONLY path this player
            -- has -- which is also why the auto-skip does not fire here.
            -- 473.9px -> 2 lines at 278 (273.1 / 196.9), 81.1px of slack on
            -- L2. L1 is at 273.1 of 278, so the first line is nearly full and
            -- a longer first word would re-break rather than clip.
            text = "DEPLOY (EQUIP ITEMS) — No attachment in hand; use Swap Attachments"
        end
    elseif ctx.has_attachment then
        -- The string that has shipped since 2H-45, less the C#7 seat token:
        -- the common case does not churn beyond that. 606.9px -> 2 lines at
        -- its 426px box (418.6 / 184.4), with about 241px (~7 words) of slack
        -- before a third line appears.
        -- NB the binding constraint is the TWO-LINE PACKING, not any single
        -- line. Greedy wrap REDISTRIBUTES: adding a word moves the break
        -- rather than instantly clipping. (Pre-C#7 this measured 627.9px with
        -- L1 at 424.0 of 426, and a mutation test adding one word there stayed
        -- at two lines and stayed green -- so that 2px was never the budget.)
        text = "DEPLOY (EQUIP ITEMS) — Drop an attachment from your hand to equip a friendly unit ("
            .. echo
            .. " echo)"
    else
        -- C#3. Nothing to drop and no swap: the prompt is only still on screen
        -- because an equip or a swap just finished (`after_action`), so the
        -- one thing left to say is how to leave. Naming btn1 verbatim for the
        -- same reason the swap arm names btn2.
        --
        -- No echo readout: there is nothing to spend it on, and engineP1Info
        -- shows it permanently anyway. 513.5px -> 2 lines at 426
        -- (395.2 / 114.4), 311.6px of slack on L2.
        text = "DEPLOY (EQUIP ITEMS) — No attachment in hand; click Done Equipping to finish"
    end
    _show_hud_prompt(text, "Done Equipping", btn2)
end

---S240: the bearer pickers' counts -- the offered units, and every row the
---equip aid shows (at least the offered ones).
---@param ctx table the decision's context
---@return integer n, integer m
function UI_Decision._equip_aid_counts(ctx)
    local n = type(ctx.valid_targets) == "table" and #ctx.valid_targets or 0
    local m = type(ctx.equip_aid) == "table" and #ctx.equip_aid or 0
    return n, math.max(n, m)
end

function UI_Decision._show_deploy_equip_target(d)
    local ctx = d.context or {}
    local item = ctx.item_name or "item"
    -- "unengaged OR deployed this phase" per the D6 FAQ line (game_rules.md:137);
    -- the wording stays short because the Target buttons already show exactly
    -- which units qualify.
    -- C#7 took the "(P1)" with the parentheses: unlike the DEPLOY prompts they
    -- held nothing but the seat, so what is left is the bare screaming name.
    -- S240 (equip aid): "(n of m can take it)" -- n the offered units, m every
    -- own unit the aid rings (blocked ones show why on hover). Widest item
    -- name (Vengeance and Retribution) at "10 of 10": 2 lines at 426px
    -- (410.1 / 266.9px, ui_spec's Arial metrics).
    local n, m = UI_Decision._equip_aid_counts(ctx)
    local text = "EQUIP — Click a highlighted friendly unit to equip "
        .. item
        .. " ("
        .. n
        .. " of "
        .. m
        .. " can take it), or Cancel"
    _show_hud_prompt(text, "Cancel", nil)
end

-- S25 Stage C (D7): the deploy-phase ally<->ally attachment swap, two picker
-- steps. Neither has HUD buttons for the choice itself -- both resolve from
-- per-unit Target buttons through onUnitTargetClick -- so btn1 is the only
-- HUD control and it is the way out.

---@param d table
function UI_Decision._show_deploy_swap_source(d)
    local ctx = d.context or {}
    local count = ctx.valid_targets and #ctx.valid_targets or 0
    -- S241 (equip aid): "(n of m can)" -- m every own unit the aid rings.
    local can = tostring(count)
    if type(ctx.equip_aid) == "table" then
        local n, m = UI_Decision._equip_aid_counts(ctx)
        can = n .. " of " .. m
    end
    local text = "SWAP ATTACHMENTS — Click the unit to move an attachment FROM (" .. can .. " can), or Cancel"
    _show_hud_prompt(text, "Cancel", nil)
end

---@param d table
function UI_Decision._show_deploy_swap_target(d)
    local ctx = d.context or {}
    local source = ctx.source_name or ctx.source_id or "that unit"
    -- S234: the partner is picked for ONE attachment of the source (it takes
    -- it, or exchanges one of the same kind for it); a context without one
    -- (an older raise) keeps the unit-level sentence.
    -- S241 (equip aid): " (n of m can)" before ", or Cancel".
    local can = ""
    if type(ctx.equip_aid) == "table" then
        local n, m = UI_Decision._equip_aid_counts(ctx)
        can = " (" .. n .. " of " .. m .. " can)"
    end
    local text
    if ctx.attachment_name then
        text = 'SWAP PARTNER — Click the ally within 1" to take '
            .. ctx.attachment_name
            .. " from "
            .. source
            .. can
            .. ", or Cancel"
    else
        text = 'SWAP PARTNER — Click the ally within 1" to exchange attachments with '
            .. source
            .. can
            .. ", or Cancel"
    end
    _show_hud_prompt(text, "Cancel", nil)
end

function UI_Decision._show_deploy_place(d)
    local staged = d.context and d.context.staged or {}
    local names = {}
    for _, e in ipairs(staged) do
        table.insert(names, e.card_name)
    end
    local list = #names > 0 and table.concat(names, ", ") or "(none)"
    local text = "DEPLOY (PLACING) — Drop the standee for: "
        .. list
        .. " — into your zone arc"
        .. ((State.round or 1) >= 2 and ' (or within 1" of an unengaged owned ally)' or "")
    -- No skip button: every staged card must be placed (echo was paid at staging).
    _show_hud_prompt(text, nil, nil)
end

function UI_Decision._show_action_select_unit(d)
    local count = d.context and d.context.activatable and #d.context.activatable or 0
    local text = "ACTION — click a unit to activate (" .. count .. " available)"
    _show_hud_prompt(text, nil, nil)
end

function UI_Decision._show_action_choose_action(d)
    local ctx = d.context or {}
    local ap = ctx.ap or 0
    -- Unit name + AP live in the engineActivation purple bar above this
    -- prompt panel; keep the prompt focused on action-mode hints to avoid
    -- the duplicate readout that survived the 2H-22 HUD slim-down.
    local mode_prefix = ""
    if ctx.mode == "charge" and ctx.charge_skill then
        -- S201: the skills panel's Rushdown button armed the next charge drag.
        mode_prefix = "[" .. string.upper(tostring(ctx.charge_skill)) .. " — drag onto an enemy to charge] | "
    elseif ctx.mode == "charge" then
        mode_prefix = "[CHARGE MODE] | "
    elseif ctx.mode == "shift" then
        mode_prefix = "[SHIFT MODE] | "
    end
    -- Single Minded banner: surface the move/attack lock + free-action state so
    -- the player knows which actions are still legal this activation (Sweep S9).
    local sm_prefix = ""
    if ctx.single_minded then
        local body
        if ctx.sm_choice == "move" then
            body = "move-locked" .. (ctx.sm_free_available and " · free move ready" or "")
        elseif ctx.sm_choice == "attack" then
            body = "attack-locked" .. (ctx.sm_free_available and " · free attack ready" or "")
        else
            body = "uncommitted: move OR attack" .. (ctx.sm_free_available and " · free action ready" or "")
        end
        sm_prefix = "[SINGLE MINDED — " .. body .. "] | "
    end
    -- S208: Speak no Evil's ban, so a player does not drop a spell that will
    -- only be refused (the drop names the reason too).
    if ctx.speak_no_evil == "unit" then
        sm_prefix = "[SPEAK NO EVIL — no spells, no action abilities this activation] | " .. sm_prefix
    elseif ctx.speak_no_evil then
        sm_prefix = "[SPEAK NO EVIL — no spells this activation] | " .. sm_prefix
    end
    -- S292 (ring C4): Dreadheart's Presence -- no attack and no charge this activation.
    if ctx.cannot_attack then
        sm_prefix = "[DREADHEART'S PRESENCE — this unit cannot attack this activation] | " .. sm_prefix
    end
    -- S208 fix round (F5): under the ban no spell can be played, so the hint does not offer the cast
    local hint = ctx.speak_no_evil and "Drop unit=Move, Click target=Attack"
        or "Drop unit=Move, Click target=Attack, Drop spell=Cast"
    if ctx.cannot_attack then
        hint = ctx.speak_no_evil and "Drop unit=Move" or "Drop unit=Move, Drop spell=Cast"
    end
    local text = sm_prefix .. mode_prefix .. hint
    -- Show "Undo Last" only when an undo snapshot is available — saves the
    -- player a click in the common case where there's nothing to revert.
    local undo_label = State.undo_available and "Undo Last" or nil
    -- S237 round 4 (P4): an armed click-to-charge (Bridge.charge_arm) asks
    -- "Charge <name>?" with Confirm and Cancel in place of End / Undo
    -- (onDecisionBtn1 / onDecisionBtn2 answer them, seat-gated).
    local armed = Bridge and Bridge._charge_armed
    if type(armed) == "table" and armed.decision == d then
        local t = State.units and State.units[armed.target_id]
        text = sm_prefix .. mode_prefix .. "Charge " .. tostring(t and t.card_name or armed.target_id) .. "?"
        _show_hud_prompt(text, "Confirm", "Cancel")
    else
        _show_hud_prompt(text, "End Activation", undo_label)
    end
    -- Show the two mode-toggle buttons. Highlight the active one so the
    -- player can tell which mode their next Drop / Click will use. Hide
    -- them entirely when the unit can't afford the 2-AP cost — entering
    -- either mode with <2 AP is a dead end (the eventual drop / click
    -- resolves with "no AP"), so surfacing the affordance invites confusion.
    local charge_cost = Config.AP_COST_CHARGE or 2
    local shift_cost = Config.AP_COST_SHIFT or 2
    -- S52 fix round: a unit that cannot melee (null printed stats / Ranged
    -- Only) cannot declare a charge, so the toggle is not offered.
    local can_charge = ap >= charge_cost
        and not (
            ctx.unit_id
            and State.units[ctx.unit_id]
            and Combat
            and Combat.melee_eligibility
            and not Combat.melee_eligibility(ctx.unit_id).valid
        )
    local can_shift = ap >= shift_cost
    -- Single Minded gating: Shift is never legal (blocked outright); Charge is
    -- an attack-kind action, so it's only offered while attack-kind is still
    -- legal (uncommitted or attack-locked, i.e. not move-locked).
    if ctx.single_minded then
        can_shift = false
        if ctx.sm_choice == "move" then
            can_charge = false
        end
    end
    -- S292 (ring C4): Dreadheart's Presence -- a charge is refused at its door.
    if ctx.cannot_attack then
        can_charge = false
    end
    UI.setAttribute("enginePromptModeCharge", "active", can_charge and "true" or "false")
    UI.setAttribute("enginePromptModeShift", "active", can_shift and "true" or "false")
    if can_charge then
        UI.setAttribute("enginePromptModeCharge", "text", ctx.mode == "charge" and "★ Charge" or "Charge")
    end
    if can_shift then
        UI.setAttribute("enginePromptModeShift", "text", ctx.mode == "shift" and "★ Shift" or "Shift")
    end
    -- Surface the unit-skills panel below the prompt. Hidden in charge
    -- mode (clicks on enemies are reserved for drag-charge target
    -- picking) and when no skill is currently usable (insufficient AP,
    -- once-per-ally consumed, etc.).
    if ctx.mode == "charge" then
        UI.setAttribute("engineSkills", "active", "false")
        UI.setAttribute("engineActiveRelics", "active", "false")
        UI.setAttribute("engineLegacies", "active", "false")
    else
        UI_Decision._show_skill_panel(ctx.available_skills or {})
        UI_Decision._show_active_relic_panel(ctx.available_active_relics or {})
        UI_Decision._show_legacy_panel(ctx.available_legacies or {})
    end
end

---S31: say WHY a compelled prompt has no buttons.
---
---A slot carrying `mandatory` paints no decline (the engine re-raises one --
---Phases._prompt_spell_slot_choice for the three list kinds,
---Phases._prompt_spell_target for a unit slot), so the HUD shows a line of text
---above two empty gaps where every other prompt in this engine puts a control.
---Unexplained that reads as a broken panel rather than as a rule, and the
---printed card the ruling came from (Dilemma of Fate, "an opponent chooses an
---effect for you to resolve") has nothing on it to explain the absence either --
---the seat being asked is not even the seat holding the card. Barter's ally
---picker is the second case and needs the line just as badly: there the seat DID
---play the card, and the reason it can no longer back out ("after you pick the
---item it should execute till end") is printed nowhere at all.
---
---Appended to the head line rather than painted as its own element: the panel
---this reaches has one text field, and a new XML element for one sentence is
---exactly the kind of addition this file's G4 rule refuses.
---
---⚠️ DEFINED HERE, ABOVE THE UNIT-SLOT RENDERER, not down beside the three
---card-pick renderers it was written for. It is a file-local, so its position is
---its visibility: left where it was, `_show_action_select_spell_target` could
---not call it and the sentence would have had to be duplicated -- two sources of
---truth for one string.
---@param ctx table Decision context ({..., mandatory?})
---@param head string The prompt line the renderer built
---@return string
local function _compelled_text(ctx, head)
    if ctx.mandatory then
        return head .. " — you must choose; this one cannot be declined."
    end
    return head
end

---S31 -- `ctx.mandatory`: the target that CANNOT be declined (Barter's ally
---picker, past the ruling's point of no return). The engine re-raises this
---prompt on a decline; the button that would send one is simply not painted.
---
---🔴 WHICH button that is depends on the arity, and getting it backwards would
---either leave the decline live or delete the only way to SUBMIT. At
---max_targets <= 1 btn1 IS the Cancel and btn2 is already hidden. Above 1, btn1
---is the multi-select DONE button (special-cased in onDecisionBtn1) and the
---Cancel has moved to btn2 — so the compelled case suppresses btn2 there and
---keeps Done, which at zero picks is already a no-op in onDecisionBtn1.
---
---DECISION_BTN_CHOICES.action_select_spell_target keeps BOTH of its "cancel"
---rows, for the same reason the three slot rows keep theirs: the engine's
---bounded re-raise is what enforces "must choose", not a missing entry here,
---and a deleted row would leave the non-mandatory raises with a dead button.
function UI_Decision._show_action_select_spell_target(d)
    local ctx = d.context or {}
    -- S29: ctx.prompt is the per-slot label a multi-slot walk supplies
    -- ("Shatter -- choose an enemy"). It is deliberately NOT written over
    -- ctx.card_name, which stays a CARD_DB key for every consumer that reads
    -- the decision rather than renders it.
    local card_name = ctx.prompt or ctx.card_name or "spell"
    local count = ctx.valid_targets and #ctx.valid_targets or 0
    local max = ctx.max_targets or 1
    -- 🔴 Spelled as an `if`, NOT `ctx.mandatory and nil or "Cancel"` -- that
    -- idiom evaluates to "Cancel" in BOTH cases (`true and nil` is nil, and
    -- `nil or "Cancel"` then falls through), so the button would have kept
    -- painting with nothing to show for the change. Same trap _show_pick_prompt
    -- documents at its own suppression.
    local cancel_label = "Cancel"
    if ctx.mandatory then
        cancel_label = nil
    end
    if max > 1 then
        -- Phase 2H-49 follow-up: multi-target picker. Accumulate clicks
        -- in main.onSpellTargetClick; btn1 = "Done (n/max)" resolves with
        -- the current selection (special-cased in onDecisionBtn1), btn2 =
        -- "Cancel" routes through DECISION_BTN_CHOICES.
        local picked = (ctx.selected and #ctx.selected) or 0
        local text = "SELECT TARGETS for "
            .. card_name
            .. " ("
            .. picked
            .. "/"
            .. max
            .. " selected, "
            .. count
            .. " valid)"
        _show_hud_prompt(_compelled_text(ctx, text), "Done (" .. picked .. ")", cancel_label)
    else
        local text = "SELECT TARGET for " .. card_name .. " (" .. count .. " valid)"
        -- S241 (equip aid): a bearer slot (Barter, Call to Arms) counts as the
        -- equip pickers do.
        if type(ctx.equip_aid) == "table" then
            local n, m = UI_Decision._equip_aid_counts(ctx)
            text = "SELECT TARGET for " .. card_name .. " (" .. n .. " of " .. m .. " can take it)"
        end
        _show_hud_prompt(_compelled_text(ctx, text), cancel_label, nil)
    end
end

---S50 round 2 (P2b): the click-order hint a multi-target skill picker appends
---to its prompt, or "" when the skill needs none. Spirit Master is the one
---picker whose two picks play DIFFERENT roles (a Spirit proxy + the enemy it
---attacks); main.lua repaints only the partner role after the first click.
---Either order still resolves -- the hint names the natural one.
---@param skill_name string|nil
---@return string
function UI_Decision._skill_target_hint(skill_name)
    local def = APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[skill_name]
    if def and def.target_filter == "spirit_ally_and_enemy" then
        return " — click the Spirit ally, then the enemy it attacks"
    end
    return ""
end

---HUD prompt for picking a target after a skill was chosen. Target
---buttons are painted on valid units by Phases._prompt_skill_target.
function UI_Decision._show_action_select_skill_target(d)
    local ctx = d.context or {}
    local skill_name = ctx.skill_name or "skill"
    local count = ctx.valid_targets and #ctx.valid_targets or 0
    local max = ctx.max_targets or 1
    if max > 1 then
        -- S11: multi-target picker (Onslaught/Sweep). Clicks accumulate in
        -- main.onUnitTargetClick; btn1 = "Done (n/min)" resolves with the
        -- current selection (special-cased in onDecisionBtn1), btn2 = "Cancel"
        -- routes through DECISION_BTN_CHOICES.
        local picked = (ctx.selected and #ctx.selected) or 0
        local min = ctx.min_targets or 1
        local text = "SKILL TARGETS — "
            .. skill_name
            .. " ("
            .. picked
            .. "/"
            .. max
            .. " selected, "
            .. count
            .. " valid)"
            .. UI_Decision._skill_target_hint(ctx.skill_name)
        _show_hud_prompt(text, "Done (" .. picked .. "/" .. min .. ")", "Cancel")
    else
        _show_hud_prompt("SKILL TARGET — " .. skill_name .. " (" .. count .. " valid)", "Cancel", nil)
    end
end

---S135 fix round: how many ENEMIES a granted attack list offers. The list
---holds (enemy, attack type) pairs since S135 -- one enemy that may be swung at
---or shot is two entries and one Target button -- so "(N valid)" counts
---distinct unit ids.
---@param targets table[]|nil
---@return integer
function UI_Decision._target_unit_count(targets)
    local seen, n = {}, 0
    for _, t in ipairs(type(targets) == "table" and targets or {}) do
        local id = type(t) == "table" and t.unit_id or t
        if id ~= nil and not seen[id] then
            seen[id] = true
            n = n + 1
        end
    end
    return n
end

---HUD prompt for driving a granted ally's free attack (Phase 2H-51). Red
---Target buttons are painted on valid enemies by Phases._prompt_granted_attack;
---btn1 = Decline. No skill / mode-toggle panels (this is a non-active ally).
function UI_Decision._show_action_granted_attack_target(d)
    local ctx = d.context or {}
    local card = ctx.card_name or "ally"
    local count = UI_Decision._target_unit_count(ctx.targets)
    -- S57: a grant may name itself (Arcane Mirroring's mirrored attack).
    local title = ctx.title or "GRANTED ATTACK"
    _show_hud_prompt(title .. " — " .. card .. " (" .. count .. " valid)", "Decline", nil)
end

---HUD prompt for Cleave's immediate free melee attack (TODO 6). The carrier's
---valid melee targets are painted as red Target buttons by
---Phases._drain_cleave_attacks; the player clicks one to fire a 0-AP melee
---attack, or clicks Decline (btn1) to drop the grant. Skills + active-relic
---panels stay hidden (the _show_hud_prompt default) so no other action can fire
---mid-prompt.
---@param d table Decision data
function UI_Decision._show_cleave_attack(d)
    local ctx = d.context or {}
    local card = ctx.card_name or "unit"
    local count = ctx.targets and #ctx.targets or 0
    -- S201: Rushdown's extra attack (Phases._drain_cleave_attacks, context.source).
    if ctx.source then
        _show_hud_prompt(
            tostring(ctx.source) .. ": " .. card .. " may attack again — click a target (" .. count .. ") or Decline",
            "Decline",
            nil
        )
        return
    end
    _show_hud_prompt(
        "CLEAVE — " .. card .. " — free melee attack: click target (" .. count .. ") or Decline",
        "Decline",
        nil
    )
end

---HUD prompt for driving a granted ally's free move (Phase 2H-51). The
---ally's movement-range circle is shown by Phases._prompt_granted_move; the
---player drags the ally standee to a destination (routed through
---main._handle_action_unit_drop under _action_mode "granted_move"). btn1 =
---Decline. A no_retaliation grant (e.g. Liastrum Stride) is flagged in text.
---Fix round 1 (2026-08-04 Phase C Task 5 review, finding 3): a max_inches
---grant (e.g. Relentless Surge's "moves up to 3 inches") is ALSO flagged in
---text now — the overlay circle (Bridge.show_movement_range) already
---reflects the cap; this is the matching text-surface fix so the prompt
---itself doesn't just say "drag to destination" with no indication the
---destination is capped well below the unit's own SPD.
function UI_Decision._show_action_granted_move(d)
    local ctx = d.context or {}
    local card = ctx.card_name or "ally"
    local cap = ctx.max_inches and (" (up to " .. ctx.max_inches .. '")') or ""
    local suffix = ctx.no_retaliation and " (no retaliation)" or ""
    -- S57: a grant may name itself (Arcane Mirroring's mirrored move).
    local title = ctx.title or "GRANTED MOVE"
    _show_hud_prompt(title .. " — " .. card .. " — drag to destination" .. cap .. suffix, "Decline", nil)
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
end

---HUD prompt for a granted AP-action sub-activation (Adrenaline / Unstoppable
---Rush, Last Wail, Entrap the Mind). The player clicks an enemy Target button
---to attack, drags the ally standee to move, picks a skill from the skills
---panel, or (S151) uses the Charge / Shift toggles. btn1 = End (ends the grant
---with budget left), Back in a charge / shift mode. The active-relic panel
---stays hidden -- relics aren't grantable.
---
---S151 live check: the text holds TWO lines beside the buttons. It names only
---what is available (an attack only with a target, a move only with a speed, a
---skill only with one listed) and the unit by the part of its name before a
---comma, so the longest case stays within 80 characters
---(s151_granted_charge_spec H5 derives the budget). The toggles get one-line
---widths here and btn1 is narrowed to its short label; _show_hud_prompt
---restores all three for every other prompt.
function UI_Decision._show_action_granted_ap_choose(d)
    local ctx = d.context or {}
    local full = tostring(ctx.card_name or "ally")
    local card = full:match("^(.-),") or full
    local budget = ctx.ap_budget or 0
    local count = UI_Decision._target_unit_count(ctx.targets)
    -- S151: the granted charge and shift (Unstoppable Rush, Last Wail, Entrap
    -- the Mind). They ride the two mode toggles the action menu already has
    -- (enginePromptModeCharge / enginePromptModeShift, beside the text): a
    -- click answers { action = "charge_mode" | "shift_mode" } and the engine
    -- re-raises this prompt in that drag mode; btn1 then reads "Back".
    local n_charge = type(ctx.charge_targets) == "table" and #ctx.charge_targets or 0
    local can_shift = ctx.can_shift == true
    if ctx.charge_mode then
        _show_hud_prompt(
            card
                .. ": drag to charge ("
                .. n_charge
                .. (n_charge == 1 and " target" or " targets")
                .. ") or click a mark",
            "Back",
            nil
        )
    elseif ctx.shift_mode then
        _show_hud_prompt(card .. ": drag to shift (no free hits)", "Back", nil)
    else
        local u = ctx.unit_id and State.units and State.units[ctx.unit_id]
        local moves = not u or (u.stats and type(u.stats.spd) == "number" and u.stats.spd > 0)
        -- S209 (For Hate's Sake): an attack, or a charge against the active enemy -- never a move.
        if ctx.attack_or_charge then
            moves = false
        end
        local verbs = {}
        if count > 0 then
            table.insert(verbs, "attack")
        end
        if moves then
            table.insert(verbs, "move")
        end
        if type(ctx.available_skills) == "table" and #ctx.available_skills > 0 then
            table.insert(verbs, "skill")
        end
        if n_charge > 0 then
            table.insert(verbs, ctx.attack_or_charge and "charge the active enemy" or "charge")
        end
        if can_shift then
            table.insert(verbs, "shift")
        end
        local list = (#verbs == 0) and "nothing to do; End" or table.concat(verbs, ", ")
        -- S209: a grant that names its source says so (For Hate's Sake).
        if type(ctx.source) == "string" and ctx.source ~= "" then
            card = "[" .. ctx.source .. "] " .. card
        end
        -- Review U1: what the budget IS. Only a balance (Entrap the Mind)
        -- spends across actions; every other grant ends after one action.
        local budget_text
        if ctx.ap_balance then
            budget_text = "(" .. budget .. " AP to spend)"
        else
            budget_text = "(1 action, " .. budget .. " AP)"
        end
        _show_hud_prompt(card .. " " .. budget_text .. ": " .. list, "End", nil)
    end
    -- _show_hud_prompt hid both toggles; re-show the ones this grant offers
    -- (never on a bot seat's prompt: it paints no buttons). One-line widths
    -- (live capture: at 80 px squeezed by the long text they wrapped to
    -- "Cha / rge"): "★ Charge" is 8 characters, bold fontSize 13, about 7 px a
    -- character = 56 px plus the button's own padding, so 88 holds it; "★ Shift"
    -- (7) fits 80. A minWidth stops the layout squeezing them below that; btn1's
    -- "End" / "Back" needs about 36 px, so 72 holds it and frees text width.
    if not UI_Decision.bot_owns_prompt() then
        UI.setAttribute("enginePromptBtn1", "preferredWidth", "72")
        UI.setAttribute("enginePromptBtn1", "minWidth", "72")
        if n_charge > 0 then
            UI.setAttribute("enginePromptModeCharge", "active", "true")
            UI.setAttribute("enginePromptModeCharge", "minWidth", "88")
            UI.setAttribute("enginePromptModeCharge", "preferredWidth", "88")
            UI.setAttribute("enginePromptModeCharge", "text", (ctx.charge_mode and "★ " or "") .. "Charge")
        end
        if can_shift then
            UI.setAttribute("enginePromptModeShift", "active", "true")
            UI.setAttribute("enginePromptModeShift", "minWidth", "80")
            UI.setAttribute("enginePromptModeShift", "text", ctx.shift_mode and "★ Shift" or "Shift")
        end
    end
    if ctx.charge_mode or ctx.shift_mode then
        -- A drag mode: the skills panel would answer a different action.
        UI.setAttribute("engineSkills", "active", "false")
    else
        -- Phase 2H-53: the ally's affordable skills are offered in the panel
        -- (resolves { action="skill", skill_name } via onSkillBtnNClick).
        UI_Decision._show_skill_panel(ctx.available_skills or {})
    end
    -- The active-relic panel stays hidden — relics aren't grantable.
    UI.setAttribute("engineActiveRelics", "active", "false")
end

---S151: the Charge / Shift toggle clicked while a granted AP action's prompt
---is up. Returns true when it handled the click (main.lua's onToggleChargeMode
---/ onToggleShiftMode then do nothing else), false when the prompt is not a
---granted one (the active unit's menu toggles as before). The seat gate is
---the HUD buttons' own (_prompt_owner_ok); the active mode's toggle is Back.
---@param player table|nil the clicking Player (XmlUI), nil from a script
---@param which string "charge" | "shift"
---@return boolean handled
function UI_Decision.granted_mode_click(player, which)
    local d = State.pending_decision
    if not (d and d.type == "action_granted_ap_choose") then
        return false
    end
    if not _prompt_owner_ok(player and player.color or nil) then
        return true
    end
    local ctx = d.context or {}
    if (which == "charge" and ctx.charge_mode) or (which == "shift" and ctx.shift_mode) then
        UI_Decision.resolve({ action = "back" })
    elseif which == "charge" then
        UI_Decision.resolve({ action = "charge_mode" })
    elseif which == "shift" then
        UI_Decision.resolve({ action = "shift_mode" })
    end
    return true
end

---S151: several chargeable enemies are in melee reach of a granted charge's
---drop. Target buttons on each; a click charges it (main.lua resolves
---{ target_id }); Cancel returns to the charge mode with nothing spent.
function UI_Decision._show_action_granted_charge_pick(d)
    local ctx = d.context or {}
    local candidates = ctx.candidates or {}
    local list = {}
    for _, uid in ipairs(candidates) do
        local u = State.units[uid]
        table.insert(list, {
            unit_id = uid,
            card_name = u and u.card_name or uid,
            attack_type = "melee",
        })
    end
    if Bridge and Bridge.show_attack_target_buttons and #list > 0 then
        Bridge.show_attack_target_buttons(list, "charge_pick")
    end
    _show_hud_prompt(
        "GRANTED CHARGE — "
            .. tostring(ctx.card_name or "ally")
            .. " — pick target ("
            .. #candidates
            .. " in reach)",
        "Cancel",
        nil
    )
end

---HUD prompt for picking a target after a skill was chosen inside a granted-AP
---sub-activation (Phase 2H-53). Target buttons are painted on valid units by
---Phases._prompt_granted_ap_skill_target; btn1 = Cancel re-prompts the
---sub-activation with no AP spent. Skills + active-relic panels stay hidden so
---the player can't fire a second skill mid-pick.
function UI_Decision._show_action_granted_ap_skill_target(d)
    local ctx = d.context or {}
    local card = ctx.card_name or "ally"
    local skill_name = ctx.skill_name or "skill"
    local count = ctx.valid_targets and #ctx.valid_targets or 0
    local max = ctx.max_targets or 1
    -- S57: a grant may name itself (Arcane Mirroring's lent skill).
    local title = ctx.title or "GRANTED SKILL"
    if max > 1 then
        -- S11: multi-target granted-AP picker (Onslaught/Sweep). Done (n/min)
        -- + Cancel, mirroring the normal multi-target skill picker HUD.
        local picked = (ctx.selected and #ctx.selected) or 0
        local min = ctx.min_targets or 1
        local text = title
            .. " — "
            .. card
            .. " — "
            .. skill_name
            .. " ("
            .. picked
            .. "/"
            .. max
            .. " selected, "
            .. count
            .. " valid)"
            .. UI_Decision._skill_target_hint(ctx.skill_name)
        _show_hud_prompt(text, "Done (" .. picked .. "/" .. min .. ")", "Cancel")
    else
        _show_hud_prompt(
            title .. " — " .. card .. " — " .. skill_name .. " — pick a target (" .. count .. " valid)",
            "Cancel",
            nil
        )
    end
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
end

---HUD prompt for a granted attack-OR-move choice (Phase 2H-52, Battle Cry).
---Shows both affordances at once: the ally's red Target buttons (painted by
---Phases._prompt_granted_choice when valid targets exist) and its
---movement-range circle. The player clicks an enemy to attack or drags the
---ally to move; btn1 = Decline. shift / skill are NOT offered, so the skills +
---active-relic panels stay hidden (same as the AP sub-activation prompt).
function UI_Decision._show_action_granted_choose(d)
    local ctx = d.context or {}
    local card = ctx.card_name or "ally"
    local count = UI_Decision._target_unit_count(ctx.targets)
    local suffix = ctx.no_retaliation and " (no retaliation)" or ""
    _show_hud_prompt(
        "GRANTED ACTION — " .. card .. " — click target (" .. count .. ") or drag to move" .. suffix,
        "Decline",
        nil
    )
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
end

---HUD prompt for picking a destination position for a position-filter
---skill (e.g. Teleport). The drop itself is the implicit confirm; the
---player can also Cancel from the HUD. The skills and active-relic
---panels are hidden so the player can't fire a second skill mid-pick.
function UI_Decision._show_action_select_skill_position(d)
    local ctx = d.context or {}
    local skill_name = ctx.skill_name or "skill"
    _show_hud_prompt(skill_name .. " — drag standee to destination", "Cancel", nil)
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
end

---HUD prompt + picker popup for discard_spell-filter skills (e.g.
---Spell Recall from Ring of Time). Lists eligible spells in the
---bearer's owner's discard. v1: slots for spells that still need a
---target are present but disabled with a "(needs target)" suffix —
---multi-target recall chain is a v2 carry-over.
function UI_Decision._show_action_select_skill_discard_spell(d)
    local ctx = d.context or {}
    local skill_name = ctx.skill_name or "skill"
    local entries = ctx.valid_spells or {}
    _show_hud_prompt(skill_name .. " — pick a spell to recall (" .. #entries .. " in discard)", "Cancel", nil)
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
    UI_Decision._show_discard_pick_panel(entries)
end

---HUD prompt + picker popup for Reforge's item pick step. Lists
---attachments in the caster's own discard. Slot clicks come from
---onDiscardPickBtnNClick (shared with Spell Recall — the slot click
---handler dispatches on pending_decision.type).
function UI_Decision._show_action_select_skill_reforge_item(d)
    local ctx = d.context or {}
    local skill_name = ctx.skill_name or "Reforge"
    local entries = ctx.valid_items or {}
    _show_hud_prompt(skill_name .. " — pick an item from discard (" .. #entries .. " available)", "Cancel", nil)
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
    UI_Decision._show_discard_pick_panel(entries)
end

---HUD prompt for Reforge's target-ally pick step. Target buttons are
---painted on valid allies by Phases._prompt_skill_reforge_target.
---onUnitTargetClick (main.lua) routes the click through
---UI_Decision.show_equip_confirm WITHOUT resolving the pending decision
---— resolving early would clear pending_decision and freeze the equip
---confirm dialog (§51 pattern).
function UI_Decision._show_action_select_skill_reforge_target(d)
    local ctx = d.context or {}
    local skill_name = ctx.skill_name or "Reforge"
    local item_name = ctx.item_name or "?"
    -- S240 (equip aid): counted as the deploy equip picker counts. Widest item
    -- name at "10 of 10": 2 lines at 426px (414.0 / 68.5px).
    local n, m = UI_Decision._equip_aid_counts(ctx)
    _show_hud_prompt(
        skill_name .. " — equip " .. item_name .. " onto an ally (" .. n .. " of " .. m .. " can take it)",
        "Cancel",
        nil
    )
end

---HUD prompt + picker popup for Necromancy's card pick (S24 Stage 7). Lists
---basic Fallen-subtype units in the caster's own discard. Reuses the
---discard-pick panel shared with Spell Recall / Reforge — the DISCARD panel
---rather than the card-pick panel precisely because a discard pile is public
---information, so the list leaks nothing and needs no hidden-info gating.
---Slot clicks come from onDiscardPickBtnNClick, which dispatches on
---pending_decision.type.
function UI_Decision._show_action_select_skill_necromancy(d)
    local ctx = d.context or {}
    local skill_name = ctx.skill_name or "Necromancy"
    local entries = ctx.valid_cards or {}
    _show_hud_prompt(
        skill_name .. " — raise a basic Fallen unit from discard (" .. #entries .. " available)",
        "Cancel",
        nil
    )
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
    UI_Decision._show_discard_pick_panel(entries)
end

---HUD prompt + card-pick panel for Call Spellbound step 1 (S24 Stage 7).
---Lists distinct Spellbound cards in the caster's DECK — hidden information,
---so this uses the shared 6-slot card-pick panel (paginated, _prompt_owner_ok
---gated via _on_swift_reaction_slot_click + CARD_PICK_TYPES), the same shape
---as Call the Fallen. Cancel via the HUD button; a slot click resolves
---{ card_name = ... } and opens the deploy-or-hand prompt below.
function UI_Decision._show_action_select_skill_call_spellbound(d)
    local ctx = d.context or {}
    local skill_name = ctx.skill_name or "Call Spellbound"
    local matches = ctx.matches or {}
    _show_hud_prompt(
        skill_name .. " — search your deck for a Spellbound card (" .. #matches .. " found)",
        "Cancel",
        nil
    )
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
    UI_Decision._show_card_pick_panel(
        "CALL SPELLBOUND",
        matches,
        { decision_type = "action_select_skill_call_spellbound" }
    )
end

---HUD prompt for Call Spellbound step 2: deploy the found card, or reveal it
---and add it to hand. No Cancel — the printed text makes hand the "Otherwise"
---fallback, not a third option (the card has already been found), so both
---buttons commit. btn2 is the only exit when the card can't be deployed.
function UI_Decision._show_action_select_skill_call_spellbound_mode(d)
    local ctx = d.context or {}
    local card_name = ctx.card_name or "?"
    local deploy_label = ctx.deployable and "Deploy" or nil
    -- S292 (ring F28): playing it costs its echo.
    local cost = tonumber(ctx.deploy_cost)
    if deploy_label and cost and cost > 0 then
        deploy_label = "Deploy (" .. tostring(cost) .. " echo)"
    end
    _show_hud_prompt(
        "CALL SPELLBOUND — " .. card_name .. ': deploy it within 6", or reveal it and add it to hand?',
        deploy_label,
        "Add to hand"
    )
end

---Drag-based charge multi-target pick: the player dropped their standee
---within 1" of more than one chargeable enemy. Paint Target buttons on
---each candidate and show a HUD prompt. Cancel snaps the standee back.
function UI_Decision._show_action_charge_pick_target(d)
    local ctx = d.context or {}
    local candidates = ctx.candidates or {}
    local list = {}
    for _, uid in ipairs(candidates) do
        local u = State.units[uid]
        table.insert(list, {
            unit_id = uid,
            card_name = u and u.card_name or uid,
            attack_type = "melee",
        })
    end
    if Bridge and Bridge.show_attack_target_buttons and #list > 0 then
        Bridge.show_attack_target_buttons(list, "charge_pick")
    end
    -- S201: a charge skill's pick (Rushdown) names the skill.
    local verb = type(ctx.skill_name) == "string" and string.upper(ctx.skill_name) or "CHARGE"
    _show_hud_prompt(verb .. " — pick target (" .. #candidates .. " in reach)", "Cancel", nil)
end

-- ============================================================
-- Active-relic decision handlers (Phase 2H-36)
-- ============================================================

---HUD prompt for picking a Fang of the Damned target. Target buttons
---are painted on valid units by Phases._prompt_relic_attack_target.
function UI_Decision._show_action_use_fang(d)
    local ctx = d.context or {}
    local attack_type = ctx.attack_type or "melee"
    local count = ctx.valid_targets and #ctx.valid_targets or 0
    _show_hud_prompt("FANG (" .. attack_type .. ") — pick a target (" .. count .. " valid)", "Cancel", nil)
end

---HUD prompt + popup for picking a Spelleater Mask spell. The spell list
---comes from State.players[owner].hand (filtered to channel/swift).
function UI_Decision._show_action_use_spelleater(d)
    local ctx = d.context or {}
    local spells = ctx.valid_spells or {}
    _show_hud_prompt("SPELLEATER — pick a spell to discard (" .. #spells .. " in hand)", "Cancel", nil)
    UI_Decision._show_spell_pick_panel(spells)
end

---Generic absorb-damage prompt. Used by Martyr's Vexillum, Protection
---skill, and future Swift "ignore N damage" spells. The context table
---carries source_label / bearer_id / target_id / damage so the prompt
---text reads naturally regardless of which mechanic queued it.
function UI_Decision._show_damage_absorb(d)
    local ctx = d.context or {}
    local source_label = ctx.source_label or "Absorb"
    local damage = ctx.damage or 0

    local bearer = ctx.bearer_id and State.units[ctx.bearer_id]
    local bearer_label
    if bearer then
        local card_name = bearer.card_name or ctx.bearer_id
        bearer_label = card_name .. " (" .. tostring(bearer.health) .. " HP)"
    else
        bearer_label = ctx.bearer_id or "?"
    end

    local target = ctx.target_id and State.units[ctx.target_id]
    local target_label = (target and target.card_name) or ctx.target_id or "?"

    _show_hud_prompt(
        source_label .. ": " .. bearer_label .. " may absorb " .. tostring(damage) .. " dmg to " .. target_label .. "?",
        "Absorb",
        "Decline"
    )
end

---HUD prompt for the Distract decision (TODO 5). Raised as a continuation on
---the on_damage_about_to_be_dealt pipeline when an attack hits the carrier or a
---nearby ally. Yes exhausts the carrier and turns the hit into a critical graze
---(1 dmg); No lets the full hit through. Resolves via DECISION_BTN_CHOICES.
---@param d table Decision data: context = {target_id, damage}
function UI_Decision._show_distract(d)
    local ctx = d.context or {}
    local damage = ctx.damage or 0

    local holder = d.unit_id and State.units[d.unit_id]
    local holder_label = (holder and holder.card_name) or d.unit_id or "?"

    local target = ctx.target_id and State.units[ctx.target_id]
    local target_label = (target and target.card_name) or ctx.target_id or "?"
    if ctx.target_id and ctx.target_id == d.unit_id then
        target_label = "itself"
    end

    _show_hud_prompt(
        "Distract: "
            .. holder_label
            .. " may exhaust to turn the "
            .. tostring(damage)
            .. "-dmg hit on "
            .. target_label
            .. " into a critical graze (1 dmg)?",
        "Yes",
        "No"
    )
end

---HUD prompt for the Persist decision (Stage 1). Raised as a continuation on
---the on_damage_about_to_be_dealt pipeline when otherwise-lethal damage would
---land on the bearer. Yes exhausts the bearer and reduces the hit so it lands
---at exactly 1 HP; No lets the unit be defeated normally. Resolves via
---DECISION_BTN_CHOICES.persist (plain Yes/No — no target picker).
---@param d table Decision data: context = {target_id, amount}
function UI_Decision._show_persist(d)
    local ctx = d.context or {}
    local amount = ctx.amount or 0

    local holder = d.unit_id and State.units[d.unit_id]
    local holder_label = (holder and holder.card_name) or d.unit_id or "?"

    _show_hud_prompt(
        "Persist: " .. holder_label .. " may exhaust to survive (" .. tostring(amount) .. " lethal damage)?",
        "Yes",
        "No"
    )
end

---HUD prompt for Hammerhaft's Heritage's optional draw (S43 / CA-50).
---
---The card reads "whenever you PLAY an item, you MAY draw a card", and until
---S43 the engine drew unconditionally on every non-relic equip in the tree --
---including a refused swap's rollback re-equip. The gate is now
---`data.reason == "play"` (see legacies.lua), and the "may" is this prompt.
---
---Raised through State.enqueue_decision with `rescue_on_clobber`, so it is
---normally answered AFTER the flow that played the item raises its own next
---prompt. Resolves via DECISION_BTN_CHOICES.hammerhafts_heritage_draw
---(plain Draw/Decline — no target picker).
---@param d table Decision data: context = {item_name, unit_id}
function UI_Decision._show_hammerhafts_heritage_draw(d)
    local ctx = d.context or {}
    local item_label = ctx.item_name or "an item"

    _show_hud_prompt("HAMMERHAFT'S HERITAGE — " .. tostring(item_label) .. " played: draw a card?", "Draw", "Decline")
end

---HUD prompt for the Overwatch decision (S21 Part 3). Raised from inside
---on_move_resolved on the NON-active holder's behalf when an enemy finishes a
---move within 6". Yes exhausts the holder for a free attack at +2 POW; No
---declines. Either way the callback resumes the mover's flow. Resolves via
---DECISION_BTN_CHOICES.overwatch (plain Yes/No — no target picker).
---@param d table Decision data: unit_id = holder, context = {mover_id}
function UI_Decision._show_overwatch(d)
    local ctx = d.context or {}

    local holder = d.unit_id and State.units[d.unit_id]
    local holder_label = (holder and holder.card_name) or d.unit_id or "?"

    local mover = ctx.mover_id and State.units[ctx.mover_id]
    local mover_label = (mover and mover.card_name) or ctx.mover_id or "?"

    _show_hud_prompt(
        "Overwatch: " .. holder_label .. " may exhaust for a free attack on " .. mover_label .. "?",
        "Yes",
        "No"
    )
end

---HUD prompt for the retaliation forfeit decision (S52 CA-26, §6.6: a
---retaliation "can be forfeited"). Raised by Combat.resolve_retaliation BEFORE
---the die, for both kinds -- an engagement free hit (move / charge / skill /
---ranged attack while engaged) and a skill-driven Counterattack / Riposte.
---The seat is the RETALIATOR's owner (d.player_key), usually the non-active
---player; it goes through the normal owner path, NOT the owner-less die_roll
---exemption, so only that seat may answer -- and, per the C#7 ruling (the seat
---is named ONCE, by the badge), the sentence does NOT carry the seat colour.
---Polarity: "Retaliate" resolves {retaliate=true} and "Forfeit"
---{retaliate=false}; the engine forfeits on `retaliate == false` or a bare
---`false` (R-S52-9). Resolves via DECISION_BTN_CHOICES.
---@param d table Decision data: unit_id = retaliator, context = {kind, retaliator_card, target_card, target_id}
function UI_Decision._show_retaliation_offer(d)
    local ctx = d.context or {}
    local label = DIE_ROLL_LABELS[ctx.kind] or "RETALIATION"
    local retaliator = d.unit_id and State.units[d.unit_id]
    local retal_label = ctx.retaliator_card or (retaliator and retaliator.card_name) or d.unit_id or "?"
    local target = ctx.target_id and State.units[ctx.target_id]
    local target_label = ctx.target_card or (target and target.card_name) or ctx.target_id or "?"
    _show_hud_prompt(
        label .. ": " .. tostring(retal_label) .. " may hit " .. tostring(target_label) .. ". Retaliate?",
        "Retaliate",
        "Forfeit"
    )
end

---HUD prompt for the Spell Immunity decision (S24 Stage 6). Raised at spell
---RESOLUTION time -- Spells._filter_immune_targets walks the cast's targets
---after the counter-spell window and before the resolver runs, prompting once
---per target that has the skill. "Ignore" opts the holder out of the spell's
---effect entirely (for an anchor-target effect like Corpse Explosion that
---voids the whole resolver); "Allow" lets it resolve normally. Either answer
---leaves the cast itself intact -- the echo is spent and the card discarded
---regardless, so this prompt can never strand an activation.
---
---Routed to the DEFENDER's seat via d.player_key (the holder's owner), like
---Persist / Protection / Distract -- the immune unit is usually the non-active
---opponent, and prompting the caster instead was the exact shape of the S22
---Distract live bug. Unlike those three the skill costs nothing and has no
---per-activation limit, so there is no exhaust/HP context to display.
---
---Resolves via DECISION_BTN_CHOICES.spell_immunity (a plain two-button choice;
---the target is already fixed by the cast, so there is no picker).
---@param d table Decision data: unit_id = holder, context = {spell_name, target_id}
function UI_Decision._show_spell_immunity(d)
    local ctx = d.context or {}

    local holder = d.unit_id and State.units[d.unit_id]
    local holder_label = (holder and holder.card_name) or d.unit_id or "?"

    local spell_label = ctx.spell_name or "this spell"

    _show_hud_prompt("SPELL IMMUNITY — " .. holder_label .. " may ignore " .. spell_label .. "?", "Ignore", "Allow")
end

---HUD prompt for the Death's Whisper decision (Phase C Task 1 / C1). Raised
---as a continuation on the on_unit_defeated pipeline (a bearer of Death's
---Whisper -- Seeker In'Gor -- is within 6" of a unit that was just
---defeated). Bottom moves the peeked top card to the bottom of the deck;
---Keep on top leaves it. Resolves via DECISION_BTN_CHOICES.deaths_whisper
---(table envelopes -- same reason as persist/overwatch).
---@param d table Decision data: context = {card}
function UI_Decision._show_deaths_whisper(d)
    local ctx = d.context or {}
    local card = ctx.card or "?"

    _show_hud_prompt("DEATH'S WHISPER — top card: " .. card .. " — place on bottom?", "Bottom", "Keep on top")
end

---HUD prompt + card-pick panel for the Call the Fallen decision (Phase C
---Task 3 / C2). Raised as a continuation on the on_unit_defeated pipeline
---(this player's killer_owner just defeated an enemy). Decline via the HUD
---button; a slot click resolves { card_name = ... } via
---UI_Decision._show_card_pick_panel + CARD_PICK_TYPES (G4 -- reuses the
---shared picker rather than standing up a new one). If the panel renders
---nothing (matches somehow empty by the time this shows -- should not
---happen live since the engine only raises this decision with #matches > 0,
---but revalidate can still race it down to empty before a redraw), Decline
---remains the only way to resolve it, which the HUD button always provides.
---@param d table Decision data: context = {matches}
function UI_Decision._show_call_the_fallen(d)
    local ctx = d.context or {}
    local matches = ctx.matches or {}

    _show_hud_prompt("CALL THE FALLEN — search your deck (" .. #matches .. " found)", "Decline", nil)
    UI_Decision._show_card_pick_panel("CALL THE FALLEN", matches, { decision_type = "call_the_fallen" })
end

---HUD prompt + card-pick panel for the Liastrum Transmuter decision (Phase C
---Task 4 / C3). Raised as a continuation on the on_unit_defeated pipeline
---(this player's killer_owner just defeated an enemy, once per activation).
---Decline via the HUD button; a slot click resolves { card_name = ... } via
---UI_Decision._show_card_pick_panel + CARD_PICK_TYPES (G4 -- reuses the
---shared picker). Each entry's label decorates with the DISCOUNTED cost
---(entry.name, not entry.label, is what the picker resolves with -- G4).
---A card needing a target follows up with the normal
---action_select_spell_target picker (Phases._prompt_spell_target), which
---UI_Decision.show already renders via its own branch.
---@param d table Decision data: context = {playable, discount}
function UI_Decision._show_liastrum_transmuter(d)
    local ctx = d.context or {}
    local playable = ctx.playable or {}
    local discount = ctx.discount or 2

    _show_hud_prompt(
        "LIASTRUM TRANSMUTER — play a spell for " .. discount .. " fewer echo (" .. #playable .. " available)",
        "Decline",
        nil
    )

    local entries = {}
    for i, card_name in ipairs(playable) do
        -- S78 F2 (LD-d): an X-cost spell's price is the X chosen after the pick
        -- (ruling LD-c), so its label says so; arithmetic on CARD_DB's raw "X"
        -- used to throw and leave the Transmuter panel unrendered.
        local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
        local label = card_name .. " (X - " .. discount .. ", you choose X)"
        if not (def and def.x_cost) then
            -- S199: the price the door charges (context.prices: Disruptor,
            -- Arcane and Spell Focus are in it); the printed cost minus the
            -- discount for a context without it.
            local p = type(ctx.prices) == "table" and tonumber(ctx.prices[card_name]) or nil
            label = card_name .. " (" .. (p or math.max(0, Config.printed_echo_cost(card_name) - discount)) .. ")"
        end
        entries[i] = { label = label, name = card_name }
    end
    UI_Decision._show_card_pick_panel(
        "LIASTRUM TRANSMUTER — " .. discount .. " fewer echo",
        entries,
        { decision_type = "liastrum_transmuter" }
    )
end

---HUD prompt + card-pick panel for the Relentless Surge decision (Phase C
---Task 5 / C4). Raised from the on_activation_start handler -- since S71
---(D-22) as a QUEUED thunk on the start drain when the activation began
---with a callback, inline on a bare fire -- the
---activating player may discard any card from hand to move the ACTIVATING
---unit itself up to 3". Decline via the HUD button; a slot click resolves
---{ card_name = ... } via UI_Decision._show_card_pick_panel + CARD_PICK_TYPES
---(G4 -- reuses the shared picker). The hand is read live from State rather
---than stashed in context, since nothing filters it (any card qualifies).
---A discard is followed by the EXISTING action_granted_move prompt (drag to
---destination + Decline) -- UI_Decision.show already renders that via its
---own branch; no new move UI.
---@param d table Decision data: context = {unit_id, card_name}
function UI_Decision._show_relentless_surge(d)
    local ctx = d.context or {}
    local card_name = ctx.card_name or "unit"

    _show_hud_prompt("RELENTLESS SURGE — discard a card to move " .. card_name .. ' up to 3"?', "Decline", nil)

    local hand = (State.players[d.player_key] and State.players[d.player_key].hand) or {}
    UI_Decision._show_card_pick_panel("DISCARD A CARD", hand, { decision_type = "relentless_surge" })
end

---HUD prompt + card-pick panel for Echo of Sarstan's spell search (S28 Stage
---A5). Raised by the swift resolver itself (effects/spells_swift.lua) at the
---responder's seat, mid-reaction to an incoming attack, whenever the caller
---did not already name a card — which from a real seat is always, since a
---swift-reaction slot click cannot carry targets.
---
---Lists distinct basic/elite spells in the caster's own DECK. Hidden
---information, so this uses the shared card-pick panel (_prompt_owner_ok
---gated via _on_swift_reaction_slot_click + CARD_PICK_TYPES, and given the
---same per-player `visibility` as enginePrompt by _show_swift_reaction_panel)
---— the same shape as Call the Fallen and Call Spellbound. It is also the
---PAGINATING picker, not the discard picker (G4): a deck can legitimately hold
---more than six distinct basic/elite spells, and a truncated legal choice is a
---correctness bug.
---
---_show_hud_prompt runs FIRST so _current_prompt_owner is set before the panel
---paints its visibility, and so the panel survives that call's default-hide
---pass. Decline via the HUD button (DECISION_BTN_CHOICES.echo_of_sarstan);
---a slot click resolves { card_name = ... }. Either way the resolver completes
---the swift exactly once — declining leaves the deck untouched.
---@param d table Decision data: context = {card_name, matches}
function UI_Decision._show_echo_of_sarstan(d)
    local ctx = d.context or {}
    local matches = ctx.matches or {}

    _show_hud_prompt(
        "ECHO OF SARSTAN — search your deck for a spell to cast free (" .. #matches .. " found)",
        "Decline",
        nil
    )
    UI_Decision._show_card_pick_panel("ECHO OF SARSTAN", matches, { decision_type = "echo_of_sarstan" })
end

---HUD prompt for Soul Sacrifice (S72, RP-11). Raised by Spells.pay_cast_cost
---when the caster's ACTIVE Griza could pay a spell's cost with health and
---survive it: Sacrifice (the unit takes N damage, no echo spent) or Pay echo.
---Nothing has been spent yet, so "Pay echo" with too little echo refuses the
---cast the ordinary way. Resolves via DECISION_BTN_CHOICES.soul_sacrifice
---(table envelopes). The seat is named once, by the badge, never in the
---sentence. Copied from _show_last_wail's shape.
---@param d table Decision data: context = {card_name, cost, unit_id, unit_card, echo}
function UI_Decision._show_soul_sacrifice(d)
    local ctx = d.context or {}
    local unit = ctx.unit_card or "This unit"
    local cost = tonumber(ctx.cost) or 0
    local spell = ctx.card_name or "this spell"
    -- S72 review lens A MINOR-1: with too little echo, "Pay echo" is a refusal
    -- of the cast (nothing spent, the card stays in hand) -- and on a reactive
    -- swift the window then re-offers the same card. Say so on the button.
    local echo = tonumber(ctx.echo)
    local decline = (echo ~= nil and echo < cost) and "Cancel cast" or "Pay echo"
    -- S199 fix round (F8): why the cost is raised (Spells.disruptor_note), when it is
    local note = (type(ctx.cost_note) == "string" and ctx.cost_note ~= "") and (" (" .. ctx.cost_note .. ")") or ""

    _show_hud_prompt(
        "SOUL SACRIFICE — "
            .. unit
            .. " takes "
            .. cost
            .. " damage instead of "
            .. cost
            .. " echo for "
            .. spell
            .. note
            .. "?",
        "Sacrifice",
        decline
    )
end

---HUD prompt for Catalyst (S77, D-3). Raised by Spells.pay_cast_cost BEFORE
---the payment, once per eligible Liastrum Accumulator (sorted id order), at
---the bearer's owner's seat: Exhaust (the cast costs 2 less; the bearer is
---exhausted when the cast pays) or Decline. When declining would leave no way
---to pay, the engine sets `cancel_on_no` and the second button reads "Cancel
---cast". The seat is named once, by the badge, never in the sentence.
---@param d table Decision data: context = {card_name, cost, reduced_cost, unit_id, unit_card, cancel_on_no}
function UI_Decision._show_catalyst(d)
    local ctx = d.context or {}
    local unit = ctx.unit_card or "this unit"
    local spell = ctx.card_name or "this spell"
    local decline = (ctx.cancel_on_no == true) and "Cancel cast" or "Decline"
    _show_hud_prompt("CATALYST — exhaust " .. unit .. " to reduce " .. spell .. "'s cost by 2?", "Exhaust", decline)
end

---HUD prompt for the Last Wail decision (Phase C Task 6 / C5). Raised as a
---continuation on the on_lethal_damage pipeline (this player's Spirit ally
---just took what would be lethal damage). Yes restores 1 HP and opens a 2 AP
---sub-activation for the spirit -- driven entirely by the EXISTING
---action_granted_ap_choose UI (attack-target buttons, drag-to-move, the
---affordable-skills panel, an End button; UI_Decision.show already renders
---that via its own branch, no new action UI here) -- before the death
---continues. No lets the unit die immediately. Resolves via
---DECISION_BTN_CHOICES.last_wail (table envelopes -- same reason as
---persist/overwatch/deaths_whisper).
---@param d table Decision data: context = {unit_id, card_name, ap}
function UI_Decision._show_last_wail(d)
    local ctx = d.context or {}
    local card_name = ctx.card_name or "?"

    _show_hud_prompt("LAST WAIL — " .. card_name .. " is destroyed — act one last time (up to 2 AP)?", "Yes", "No")
end

---HUD prompt + shared card-pick panel for Jinx (S24 Stage 9): a Jinx bearer
---was defeated, so each opponent discards a card of their own choosing.
---
---Owned by the DISCARDING player, not by the bearer's owner — d.player_key is
---the opponent. That is what makes the hidden information safe: _show_hud_
---prompt's visibility write and _on_swift_reaction_slot_click's
---_prompt_owner_ok gate both key off the prompt owner, and this panel lists
---that owner's own hand.
---
---The discard is MANDATORY ("each opponent discards a card" — no "may"), so
---there is no Decline. btn1 is a FALLBACK, not an escape: it resolves
---{ auto = true }, which carries no card_name, and the engine treats a choice
---with no card_name exactly like a refusal — it still discards, just the last
---card. It exists so the prompt is answerable even on a render that paints no
---slots, which would otherwise be an unanswerable prompt holding
---process_defeat's continuation drain open forever.
---@param d table Decision data: context = {source_label, hand}
function UI_Decision._show_jinx_discard(d)
    local ctx = d.context or {}
    local source = ctx.source_label or "A Jinx unit"
    -- ctx.hand is a live ALIAS of State.players[player_key].hand, so the
    -- fallback resolves to the same table; it only matters for a decision
    -- rebuilt without the alias (a scripted resolve, or a future raiser).
    local hand = ctx.hand or (State.players[d.player_key] and State.players[d.player_key].hand) or {}

    if ctx.feverish then
        -- S217: Malwat Cauldron's Feverish Study rides this prompt.
        _show_hud_prompt(
            "FEVERISH STUDY — "
                .. tostring(ctx.units_in_discard or 0)
                .. " unit(s) in your discard pile (2 or less): you MUST discard a card.",
            "Discard last card",
            nil
        )
    else
        _show_hud_prompt("JINX — " .. source .. " was defeated: you MUST discard a card.", "Discard last card", nil)
    end
    local rendered = UI_Decision._show_card_pick_panel("DISCARD A CARD", hand, { decision_type = "jinx_discard" })
    if not rendered then
        -- Panel painted nothing (empty hand — the engine guards against
        -- raising in that state, so this is the belt to its braces). Say so
        -- and relabel the button: "Discard last card" would be a lie, and the
        -- engine's discard is a no-op on an empty hand anyway.
        _show_hud_prompt("JINX — " .. source .. " was defeated, but you have no card to discard.", "OK", nil)
    end
end

-- ============================================================
-- S24 Stage 8: the orphan legacy decision types (lua/effects/legacies.lua).
--
-- Every type below used to fall through UI_Decision.show's dispatch chain to
-- the "no UI handler" arm, which prints a refusal and returns false -- and
-- main.lua treats a false return as a refusal. So these reactions were
-- silently LOST, not hung: the engine could be perfectly correct and no
-- player could ever answer one. The engine half (G2 continuations, mandatory
-- on_refused, rescue_on_clobber, revalidate) landed earlier in this stage;
-- this is the render half G3 demands in the same change.
--
-- No new picker and no new XML (G4). Two-button reactions use
-- _show_hud_prompt; list reactions reuse the SHARED card-pick panel through
-- _show_pick_prompt below. Every two-button DECISION_BTN_CHOICES entry uses
-- TABLE ENVELOPES -- onDecisionBtn2 only resolves for a truthy choices[2], so
-- a bare `false` in slot 2 makes the second button DEAD (that shipped once as
-- the S21 Overwatch defect, where the No button fired the shot), and every
-- engine callback tests the FIELD rather than the envelope's truthiness.
--
-- Two of the ten orphans are deliberately absent from this block:
--   * entrap_the_mind -- the engine sweep DELETED that bespoke type and routed
--     the effect through Phases._run_granted_ap_action, so it renders on the
--     EXISTING action_granted_ap_choose UI (attack-target buttons,
--     drag-to-move, the affordable-skills panel, an End button). Nothing to
--     add here; a branch for it now would be dead code.
--   * soul_tethering went the other way -- the one composite decision became
--     THREE chained steps, so it needs three handlers, not one.
-- ============================================================

---HUD prompt + shared card-pick panel, with the empty-panel case handled.
---
---_show_card_pick_panel returns false when it painted nothing -- every entry
---invalid, or a revalidate raced the list down to empty between the raise and
---the render. The HUD prompt is then the only thing on screen, so this
---repaints it with `empty_text` to say so. Without that the player is left
---reading a prompt that refers to a list which is not there, with no
---indication that the decline button is the only live control (the prompt is
---still answerable -- btn1 always is -- but only by guessing).
---@param text string Prompt text when the panel rendered
---@param empty_text string Prompt text when the panel rendered nothing
---@param btn1_label string Label for the decline/cancel HUD button
---@param title string Card-pick panel title
---@param entries table[] Panel entries: strings, or {label?, name?} tables
---@param decision_type string Registers the type in CARD_PICK_TYPES so its
---  slot clicks resolve the decision with { card_name = entry.name }
---@param mandatory? boolean S31 -- the answer is COMPELLED, so paint no
---  decline button: the panel entries become the only way to answer. Set only
---  by the three LIST target-slot renderers, from `d.context.mandatory`; every
---  other caller of this helper omits it and is unchanged. (The fourth slot
---  kind, a unit slot, is compelled through the same context flag but does not
---  come through here -- it has no card-pick panel, so
---  `_show_action_select_spell_target` suppresses its own button directly.)
---@return boolean rendered `true` if the panel painted
local function _show_pick_prompt(text, empty_text, btn1_label, title, entries, decision_type, mandatory)
    -- 🔴 Spelled as an `if`, NOT `mandatory and nil or btn1_label` -- that
    -- idiom evaluates to btn1_label in BOTH cases (`true and nil` is nil, and
    -- `nil or btn1_label` then falls through to the label), so the button would
    -- have kept painting with nothing to show for the change.
    local first_label = btn1_label
    if mandatory then
        first_label = nil
    end
    _show_hud_prompt(text, first_label, nil)
    local rendered = UI_Decision._show_card_pick_panel(title, entries, { decision_type = decision_type })
    if not rendered then
        -- 🔴 THE EMPTY REPAINT KEEPS ITS BUTTON EVEN WHEN THE CHOICE IS
        -- COMPELLED, and that is the point rather than an oversight. A panel
        -- that painted nothing plus a suppressed decline is a prompt with no
        -- live control at all -- a freeze, and strictly worse than the decline
        -- the ruling removed. The engine guards against raising over an empty
        -- option list (Phases._walk_target_slots aborts or skips first), so
        -- reaching here at all means the RENDER failed, not that the player is
        -- being let off: the button is the fault exit, and the walk's bounded
        -- re-raise turns pressing it into three more attempts to paint before
        -- it gives up. Suppressing it would make that bound unreachable, since
        -- nothing could answer.
        _show_hud_prompt(empty_text, btn1_label, nil)
    end
    return rendered
end

---HUD prompt + card-pick panel for the generic optional discard (S204, Nar'Tak
---stage 7): "you may discard a card. If you do, ..." -- Syphon and Harvest in
---the cast-cost seam (Spells.offer_cost_reducers). The candidates are the
---seat's own hand cards the engine offers (never the spell being played); a
---slot click resolves { card_name = ... } through the shared card-pick panel +
---CARD_PICK_TYPES; the HUD button declines ("Cancel cast" when declining would
---leave no way to pay, `cancel_on_no`). The seat is named once, by the badge.
---@param d table Decision data: context = {source, card_name, cost, reduced_cost, reduction, candidates, cancel_on_no}
function UI_Decision._show_optional_discard(d)
    local ctx = d.context or {}
    local source = string.upper(tostring(ctx.source or "Discard"))
    local spell = ctx.card_name or "this spell"
    local decline = (ctx.cancel_on_no == true) and "Cancel cast" or "Decline"
    local text
    local empty_text = source .. " — no card left to discard."
    if ctx.demand == true then
        -- S205 Demand Spell: the defender's answer, after the roll and before
        -- the damage. The SAME words whether or not a spell is offered (the
        -- empty repaint included), so nothing on screen tells the hand.
        local labels = { crit_hit = "critical hit", hit = "hit", graze = "graze", crit_graze = "critical graze" }
        text = source
            .. " — "
            .. tostring(ctx.attacker_card or "the attacker")
            .. "'s attack on "
            .. tostring(ctx.target_card or "your unit")
            .. " rolled a "
            .. tostring(labels[ctx.result_type] or ctx.result_type or "?")
            .. " ("
            .. tostring(ctx.damage or "?")
            .. " damage). Discard a spell, or it deals "
            .. tostring(ctx.bonus or "?")
            .. " extra ("
            .. tostring(ctx.damage_if_declined or "?")
            .. ")."
        empty_text = text
        decline = tostring(ctx.decline_label or "Decline")
    elseif ctx.bloodboil == true then
        -- S207 Bloodboil: the opponent played a spell during its activation.
        text = source
            .. " — "
            .. tostring(ctx.spell or "a spell")
            .. " was played"
            .. (ctx.cancelled and " (cancelled)" or "")
            .. ". You may discard a card: if you do, an ally of yours makes a melee attack against "
            .. tostring(ctx.active_card or "the active enemy")
            .. "."
    elseif ctx.cast_cost == true or ctx.cost ~= nil then
        text = source
            .. " — discard a card to reduce "
            .. spell
            .. "'s cost by "
            .. tostring(ctx.reduction or "?")
            .. " ("
            .. tostring(ctx.cost or "?")
            .. " -> "
            .. tostring(ctx.reduced_cost or "?")
            .. ")?"
    else
        text = source .. " — you may discard a card."
    end
    local entries = type(ctx.candidates) == "table" and ctx.candidates or {}
    -- An empty list is answerable (the decline button), not a render fault: paint the prompt alone. The shared
    -- panel would print its red "has no valid entries" line to the whole table -- for Demand Spell that line told
    -- the attacker the defender holds no spell (seen live, Nar'Tak playtest 2026-12-08).
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, decline, nil)
        return
    end
    _show_pick_prompt(text, empty_text, decline, "DISCARD A CARD", entries, "optional_discard")
end

---HUD prompt + card-pick panel for Andravon's Protection (S24 Stage 8).
---Raised as a continuation on the on_damage_about_to_be_dealt pipeline
---whenever a source is about to damage an ally this player owns: discard a
---card to prevent up to 3 of that damage. Decline via the HUD button; a slot
---click resolves { card_name = ... } through the shared card-pick panel +
---CARD_PICK_TYPES (G4 -- no new picker), which is exactly what the engine
---callback tests.
---
---The engine offers no amount sub-pick ("up to 3" always prevents the most it
---can), so the prompt states the amount it WILL prevent -- ctx.prevent,
---already math.min(3, damage) -- rather than repeating the card's "up to 3"
---and leaving the player expecting a second choice that never comes.
---
---The defended ally is NAMED. This legacy fires on every damage instance all
---game (spell, aura, terrain, retaliation), including consecutive ticks of one
---AoE across several of your units, so "prevent 3 of 5" is unanswerable
---without knowing who is being hit.
---@param d table Decision data: context = {target_id, damage, prevent, hand}
function UI_Decision._show_andravons_protection(d)
    local ctx = d.context or {}
    local damage = ctx.damage or 0
    local prevent = ctx.prevent or math.min(3, damage)
    -- S290: the figures the outcome line says ("prevented 3 of 3 (fully
    -- prevented: Frailty adds no damage)"): the damage before Frailty and what
    -- is prevented of it, then what Frailty does (Legacies._andravon_figures).
    local note = ""
    if tonumber(ctx.base) and tonumber(ctx.prevented) then
        damage, prevent = ctx.base, ctx.prevented
        local extra = tonumber(ctx.frailty_extra) or 0
        if extra > 0 then
            note = (ctx.prevented >= ctx.base) and " (fully prevented: Frailty adds no damage)"
                or (" (Frailty adds " .. tostring(extra) .. ")")
        end
    end

    local target = ctx.target_id and State.units[ctx.target_id]
    local target_label = (target and target.card_name) or ctx.target_id or "?"

    -- ctx.hand is a live ALIAS of State.players[player_key].hand, so the
    -- fallback resolves to the same table; it only matters for a decision
    -- rebuilt without the alias (a scripted resolve, or a future raiser).
    local hand = ctx.hand or (State.players[d.player_key] and State.players[d.player_key].hand) or {}

    _show_pick_prompt(
        "ANDRAVON'S PROTECTION — discard a card to prevent "
            .. tostring(prevent)
            .. " of "
            .. tostring(damage)
            .. " dmg to "
            .. target_label
            .. note
            .. "?",
        "ANDRAVON'S PROTECTION — no card left to discard for " .. target_label .. ".",
        "Decline",
        "DISCARD A CARD",
        hand,
        "andravons_protection"
    )
end

---HUD prompt + card-pick panel for Caldera's Fist (S24 Stage 8). Raised as a
---continuation on the on_damage_about_to_be_dealt pipeline while an ally you
---own is attacking or being attacked: destroy an item equipped to it to make
---the hit 2 harder or 2 softer.
---
---The choice is genuinely three-way (which item x which sign, plus decline)
---and does not fit a two-button HUD, so the ENGINE flattens every
---(item, modifier) pair -- across both units when attacker and defender are
---both yours -- into one ready-made option list. ctx.options is already
---{label, name} with an opaque per-option key ("cf1", "cf2", ...) in `name`,
---and the engine callback looks the answer up in a closure-local map keyed by
---exactly those strings. RENDER IT VERBATIM: rebuilding the list here would
---have to reproduce that key mapping, and a mismatch resolves as a decline.
---Decline itself is the HUD button, which is what keeps the card's "may".
---@param d table Decision data: context = {unit_id, item_name, is_attack, damage, options}
function UI_Decision._show_calderas_fist(d)
    local ctx = d.context or {}
    local damage = ctx.damage or 0
    local options = ctx.options or {}
    local side = ctx.is_attack and "outgoing" or "incoming"

    _show_pick_prompt(
        "CALDERA'S FIST — destroy an item to change this " .. side .. " " .. tostring(damage) .. "-dmg hit?",
        "CALDERA'S FIST — no item can be destroyed for this hit.",
        "Decline",
        "CALDERA'S FIST",
        options,
        "calderas_fist"
    )
end

---HUD prompt for Divine Retribution (S24 Stage 8). Raised on
---on_damage_prevented: an attack against an ally you own was fully prevented,
---so THAT ally may strike back at THAT enemy. Both models are fixed by the
---card, so this is a plain two-button prompt with no picker and no
---onUnitTargetClick branch -- the engine deliberately IGNORES any
---choice.retaliator_id arriving from the UI, because substituting a different
---ally was the pre-Stage-3 bug.
---
---Naming trap for future editors: in this context `target_id` is the ENEMY
---ATTACKER (the unit being struck), and `retaliator_id` is the defended ally
---doing the striking -- not the other way round. The prompt reads
---"<retaliator> may strike <target>" for that reason.
---
---Resolves via DECISION_BTN_CHOICES.divine_retribution (table envelopes --
---same reason as persist/overwatch).
---@param d table Decision data: context = {retaliator_id, target_id, retaliator_card, target_card}
function UI_Decision._show_divine_retribution(d)
    local ctx = d.context or {}

    local retaliator = ctx.retaliator_id and State.units[ctx.retaliator_id]
    local retaliator_label = ctx.retaliator_card or (retaliator and retaliator.card_name) or ctx.retaliator_id or "?"

    local target = ctx.target_id and State.units[ctx.target_id]
    local target_label = ctx.target_card or (target and target.card_name) or ctx.target_id or "?"

    _show_hud_prompt(
        "DIVINE RETRIBUTION — " .. retaliator_label .. " may strike " .. target_label .. "?",
        "Yes",
        "No"
    )
end

---HUD prompt + card-pick panel for Dreadful Command (S24 Stage 8). Raised
---after one of your spells resolves: a Fallen ally may immediately attack or
---move. This type is the ALLY PICK ONLY -- the pick pushes an
---{ action = "attack_or_move" } entry onto the activation's granted_actions
---and hands straight off to the EXISTING action_granted_choose UI (Target
---buttons, drag-to-move, Decline), which UI_Decision.show already renders via
---its own branch. No new action UI here, and no onUnitTargetClick branch.
---
---ctx.entries is ready-made { label = card_name, name = unit_id }: unit ids
---ride in `name` because the shared panel resolves { card_name = entry.name }
---(the Liastrum Transmuter / Dreadful Command precedent for non-card values).
---Decline via the HUD button.
---@param d table Decision data: context = {eligible, entries}
function UI_Decision._show_dreadful_command(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local count = (ctx.eligible and #ctx.eligible) or #entries

    _show_pick_prompt(
        "DREADFUL COMMAND — a Fallen ally may attack or move (" .. count .. " eligible)",
        "DREADFUL COMMAND — no Fallen ally can act.",
        "Decline",
        "PICK AN ALLY",
        entries,
        "dreadful_command"
    )
end

---HUD prompt + card-pick panel for Essence Burst (S72, RP-11 / D-9). Raised
---after one of your spells resolves, when the allies it healed are engaged
---with TWO OR MORE enemies (one is struck without asking): pick the enemy that
---takes damage equal to the spell's printed cost. Mandatory -- the button is
---the "Auto" fallback (first sorted), never a decline (the jinx_discard shape).
---
---ctx.entries is ready-made { label = card_name, name = unit_id } -- unit ids
---ride in `name` because the shared panel resolves { card_name = entry.name }
---(the Dreadful Command precedent). The seat is named once, by the badge.
---@param d table Decision data: context = {card_name, cost, eligible, entries}
function UI_Decision._show_essence_burst(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local cost = tonumber(ctx.cost) or 0
    local spell = ctx.card_name or "your spell"

    _show_pick_prompt(
        "ESSENCE BURST — " .. cost .. " damage to one enemy engaged with a healed ally (" .. spell .. ")",
        "ESSENCE BURST — no enemy listed; Auto strikes the first.",
        "Auto",
        "PICK AN ENEMY",
        entries,
        "essence_burst"
    )
end

---HUD prompt + card-pick panel for Mystic Reverberation (S73, RP-11; Kar-Mamok).
---Raised after one of your basic / elite spells resolved and affected the
---EXHAUSTED Kar-Mamok: you may repeat its effects on another unit within 6"
---that is a legal target for the slot Kar-Mamok held. Optional -- btn1 is
---Decline.
---
---ctx.entries is ready-made { label = card_name, name = unit_id } -- unit ids
---ride in `name` because the shared panel resolves { card_name = entry.name }
---(the Dreadful Command / Essence Burst precedent). An empty list paints no
---panel and leaves Decline as the only control (_show_pick_prompt's empty
---repaint). The seat is named once, by the badge -- never in the sentence.
---@param d table Decision data: context = {card_name, bearer_id, entries}
function UI_Decision._show_mystic_reverberation(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local spell = ctx.card_name or "the spell"
    local empty_text = 'MYSTIC REVERBERATION — no other unit within 6" can take ' .. tostring(spell) .. "."

    -- An empty list is answerable (Decline), not a render fault: paint the
    -- Decline-only prompt directly instead of letting the shared panel print
    -- its red "has no valid entries" line for a list that was legitimately empty.
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end

    _show_pick_prompt(
        "MYSTIC REVERBERATION — repeat " .. tostring(spell) .. ' on another unit within 6"',
        empty_text,
        "Decline",
        "PICK A UNIT",
        entries,
        "mystic_reverberation"
    )
end

---HUD prompt + card-pick panel for Necrophage (S74, register D-2; Barrow
---Defiler). Raised at the Defiler's activation start: you may banish a unit
---card from any discard pile, and the Defiler gains its skills until the end of
---this activation. Optional -- btn1 is Decline.
---
---ctx.entries is ready-made { label = "<card> (your / opponent's discard)",
---name = "<owner>|<card>" } -- the owner rides in the value so the same name in
---both discards is unambiguous. The seat is named once, by the badge.
---@param d table Decision data: context = {unit_id, card_name, entries}
function UI_Decision._show_necrophage(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local empty_text = "NECROPHAGE — no unit card is left in any discard pile."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    _show_pick_prompt(
        "NECROPHAGE — you may banish a unit from any discard; "
            .. "this unit gains its abilities until the end of its activation",
        empty_text,
        "Decline",
        "BANISH A UNIT",
        entries,
        "necrophage"
    )
end

---HUD prompt + card-pick panel for Convoke Fallen (S77, D-3 batch 3; Mashr).
---Raised from the ordered on_unit_defeated drain when the bearer is defeated:
---you may search your deck for a Fallen unit of its rank or lower and play it
---exhausted, without echo, in its place, equipped with its attachments.
---Optional -- btn1 is Decline (no search, no shuffle).
---
---ctx.entries is ready-made { label = "<card> (<rank>)", name = "<card>" }.
---The seat is named once, by the badge.
---@param d table Decision data: context = {unit_id, card_name, rank, entries}
function UI_Decision._show_convoke_fallen(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local empty_text = "CONVOKE FALLEN — no eligible Fallen unit is left in your deck."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    local who = ctx.card_name and (tostring(ctx.card_name) .. " was defeated: ") or ""
    _show_pick_prompt(
        "CONVOKE FALLEN — "
            .. who
            .. "you may play a Fallen unit of its rank or lower from your deck in its place, "
            .. "exhausted and equipped with its attachments",
        empty_text,
        "Decline",
        "PLAY A FALLEN UNIT",
        entries,
        "convoke_fallen"
    )
end

---HUD prompt + card-pick panel for Ark's Vision (S135; Ark of Lamentation):
---"Whenever you look at one or more cards from the top of your deck, you may
---reveal one of them. If it is a spell, draw that card. Otherwise, place it on
---top of your deck and gain 2 echo." Raised before the effect that looked
---finishes (FAQ p16). ctx.entries is ready-made { label = "<card> -- <what
---happens>", name = "<index>" }; btn1 is Decline. The seat is named once, by
---the badge.
---@param d table Decision data: context = {card_name, source, cards, entries}
function UI_Decision._show_arks_vision(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local empty_text = "ARK'S VISION — there is no looked-at card to reveal."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    _show_pick_prompt(
        "ARK'S VISION — you looked at the top of your deck: you may reveal one of those cards "
            .. "(a spell is drawn; anything else stays on top and you gain 2 echo)",
        empty_text,
        "Decline",
        "REVEAL A CARD",
        entries,
        "arks_vision"
    )
end

---HUD prompt + card-pick panel for Salvage (S78). Raised after the mill: the
---caster may return a basic or elite non-unit card from their discard pile to
---their hand. ctx.entries is { label = "<card> (<rank>)", name = "<card>" };
---btn1 is Decline. The seat is named once, by the badge.
---@param d table Decision data: context = {card_name, entries}
function UI_Decision._show_salvage_pick(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local empty_text = "SALVAGE — no basic or elite non-unit card is in your discard pile."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    _show_pick_prompt(
        "SALVAGE — you may return a basic or elite non-unit card from your discard pile to your hand",
        empty_text,
        "Decline",
        "RETURN A CARD",
        entries,
        "salvage_pick"
    )
end

---HUD prompt + card-pick panel for Demand Confession's first step (S78): the
---caster may reveal a card from their hand. ctx.entries is { label = "<card>
---(cost N)", name = "<card>" }; btn1 is Decline (nothing happens).
---@param d table Decision data: context = {card_name, entries}
function UI_Decision._show_demand_confession_reveal(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local empty_text = "DEMAND CONFESSION — you have no card to reveal."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    _show_pick_prompt(
        "DEMAND CONFESSION — you may reveal a card from your hand; your opponent may then reveal one of the same cost",
        empty_text,
        "Decline",
        "REVEAL A CARD",
        entries,
        "demand_confession_reveal"
    )
end

---HUD prompt + card-pick panel for Demand Confession's answer (S78), at the
---OPPONENT's seat: reveal a hand card of the revealed card's cost, or not --
---and then the caster looks at this hand and chooses a discard. ctx.entries is
---only the matching cards; btn1 "Don't reveal" resolves "decline".
---@param d table Decision data: context = {card_name, revealed, cost, entries}
function UI_Decision._show_demand_confession_answer(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local cost = tostring(ctx.cost or 0)
    local empty_text = "DEMAND CONFESSION — you have no card of cost " .. cost .. " to reveal."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Don't reveal", nil)
        return
    end
    _show_pick_prompt(
        "DEMAND CONFESSION — your opponent revealed "
            .. tostring(ctx.revealed or "a card")
            .. " (cost "
            .. cost
            .. "). Reveal a card of the same cost, or they look at your hand and choose one for you to discard",
        empty_text,
        "Don't reveal",
        "REVEAL A COST " .. cost .. " CARD",
        entries,
        "demand_confession_answer"
    )
end

---HUD prompt + card-pick panel for Demand Confession's last step (S78), at the
---CASTER's seat: the opponent's hand (names), one to discard. Mandatory --
---btn1 "Auto" ({auto=true}) discards the first listed. 🔴 HIDDEN INFORMATION:
---this is the one panel that lists the other seat's hand; it is owned by the
---caster, so outside hot seat only the caster's colour sees it.
---@param d table Decision data: context = {card_name, opponent, entries}
function UI_Decision._show_demand_confession_discard(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    _show_pick_prompt(
        "DEMAND CONFESSION — choose a card from your opponent's hand for them to discard",
        "DEMAND CONFESSION — no card listed; Auto discards the first.",
        "Auto",
        "OPPONENT'S HAND",
        entries,
        "demand_confession_discard"
    )
end

---HUD prompt + card-pick panel for Enforce Balance's discard (S79 F1, EB-a), at
---the OPPONENT's seat -- the seat that "must discard one card at a time": its
---own hand, one card per prompt. Mandatory -- btn1 "Auto" ({auto=true})
---discards the first listed. The badge names the seat; the sentence names none.
---@param d table Decision data: context = {card_name, remaining, entries}
function UI_Decision._show_enforce_balance_discard(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local remaining = tonumber(ctx.remaining) or 1
    _show_pick_prompt(
        "ENFORCE BALANCE — your opponent cast Enforce Balance: choose a card to discard (" .. remaining .. " to go)",
        "ENFORCE BALANCE — no card listed; Auto discards the first.",
        "Auto",
        "DISCARD A CARD",
        entries,
        "enforce_balance_discard"
    )
end

---HUD prompt + card-pick panel for Triumvirate Liturgy's "refresh an ally"
---(S78), at the seat of whichever player resolves it. ctx.entries is
---{ label = <card>, name = <unit id> } -- that seat's exhausted units.
---Mandatory -- btn1 "Auto" ({auto=true}) refreshes the first listed.
---@param d table Decision data: context = {card_name, entries}
function UI_Decision._show_triumvirate_refresh(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    _show_pick_prompt(
        "TRIUMVIRATE LITURGY — refresh an ally (it can activate again this action phase)",
        "TRIUMVIRATE LITURGY — no ally listed; Auto refreshes the first.",
        "Auto",
        "REFRESH AN ALLY",
        entries,
        "triumvirate_refresh"
    )
end

---HUD prompt for Choice of Malady (S78), at the TARGET's owner's seat: exhaust
---the chosen unit, or the caster draws three cards. btn1 "Exhaust" resolves
---{exhaust=true}, btn2 "Don't" {exhaust=false}. The seat is named once, by the
---badge.
---@param d table Decision data: context = {card_name, unit_id, unit_card}
function UI_Decision._show_choice_of_malady(d)
    local ctx = d.context or {}
    local who = tostring(ctx.unit_card or ctx.unit_id or "your unit")
    _hide_swift_reaction_panel()
    _show_hud_prompt(
        "CHOICE OF MALADY — exhaust " .. who .. "? If you don't, your opponent draws three cards.",
        "Exhaust",
        "Don't"
    )
end

---HUD prompt + card-pick panel for Penance (S76; Expiatrine Scourge). Raised
---immediately before the bearer's attack die by Combat.offer_penance: you may
---deal up to ctx.max (= min(level, health)) damage to the bearer, and the
---attack deals the amount chosen as extra damage, provided any of it was
---suffered (ruling PN-2', S76 F2). Optional --
---btn1 is Decline (0). ctx.options is { "1", "2" } (as many as ctx.max); a
---slot click resolves { card_name = "<n>" }. The seat is named once, by the
---badge.
---@param d table Decision data: context = {unit_id, card_name, target_id, target_card, attack_type, max, options}
function UI_Decision._show_penance(d)
    local ctx = d.context or {}
    local entries = {}
    for _, v in ipairs(ctx.options or {}) do
        entries[#entries + 1] = { name = v, label = "Deal " .. tostring(v) }
    end
    local who = tostring(ctx.card_name or d.unit_id or "?")
    local tgt = tostring(ctx.target_card or ctx.target_id or "?")
    local empty_text = "PENANCE — no amount is available."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    _show_pick_prompt(
        "PENANCE — deal up to "
            .. tostring(ctx.max or #entries)
            .. " damage to "
            .. who
            .. "? Its attack on "
            .. tgt
            .. " deals that much extra.",
        empty_text,
        "Decline",
        "PENANCE",
        entries,
        "penance"
    )
end

---HUD prompt for Sentinel (S77; Gilded Sentries). Raised after an enemy's
---attack resolves: exhaust the bearer to charge that attacker. btn1 "Charge"
---resolves {charge=true}, btn2 "Decline" {charge=false}
---(DECISION_BTN_CHOICES.sentinel). The seat is named once, by the badge.
---@param d table Decision data: context = {unit_id, card_name, target_id, target_card}
function UI_Decision._show_sentinel(d)
    local ctx = d.context or {}
    local who = tostring(ctx.card_name or ctx.unit_id or "?")
    local tgt = tostring(ctx.target_card or ctx.target_id or "?")
    _hide_swift_reaction_panel()
    _show_hud_prompt("SENTINEL — exhaust " .. who .. " to charge " .. tgt .. "?", "Charge", "Decline")
end

---HUD prompt + card-pick panel for Unleash (S77; Discordant Voice). Raised when
---an ally activates within 1" of the bearer: exhaust it to charge an enemy.
---ctx.entries is { label = <enemy card>, name = <enemy unit id> } -- one per
---legal charge target; a slot click resolves { card_name = <id> } (picking IS
---the yes). btn1 is Decline. The seat is named once, by the badge.
---@param d table Decision data: context = {unit_id, card_name, entries}
function UI_Decision._show_unleash(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local who = tostring(ctx.card_name or ctx.unit_id or "?")
    local empty_text = "UNLEASH — no enemy can be charged."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    _show_pick_prompt(
        "UNLEASH — you may exhaust " .. who .. " to charge an enemy",
        empty_text,
        "Decline",
        "CHARGE AN ENEMY",
        entries,
        "unleash"
    )
end

---HUD prompt + card-pick panel for the generic `ability_choice` (S200; Stance
---on Knight of the Takras). ctx.options is { key, label, tooltip? } (any number:
---past SWIFT_REACTION_MAX_SLOTS the panel pages, with a More slot); a slot click
---resolves { card_name = <key> }. The panel carries no tooltips, so each
---option's tooltip is written into the HUD text. `ctx.text` is NOT painted (the
---HUD is one line): a prompt puts its essential sentence in `title`. Mandatory: btn1 paints
---only on the empty-panel fault exit ({ auto = true } -> the default). The seat
---is named once, by the badge.
---@param d table Decision data: context = {source, unit_id, card_name, title, text, options, default}
function UI_Decision._show_ability_choice(d)
    local ctx = d.context or {}
    local source = tostring(ctx.source or "Ability")
    local entries = {}
    local lines = {}
    for _, o in ipairs(ctx.options or {}) do
        if type(o) == "table" and o.key ~= nil then
            local label = tostring(o.label or o.key)
            entries[#entries + 1] = { label = label, name = o.key }
            if o.tooltip then
                lines[#lines + 1] = label .. ": " .. tostring(o.tooltip)
            end
        end
    end
    local title = ctx.title or (source .. ": choose")
    local text = string.upper(title)
    if #lines > 0 then
        -- one line, as every HUD prompt (no prompt paints a newline)
        text = text .. " — " .. table.concat(lines, "; ")
    end
    local empty_text = string.upper(source) .. " — nothing to choose; Continue takes the default."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Continue", nil)
        return
    end
    _show_pick_prompt(text, empty_text, "Continue", "CHOOSE ONE", entries, "ability_choice", true)
end

---HUD prompt + card-pick panel for Command Beast (S77; Irynia and Aratan).
---Raised at the bearer's activation start: a basic or elite Beast ally within
---6" may move. ctx.entries is { label = <card>, name = <unit id> }; a slot click
---resolves { card_name = <id> } and the EXISTING granted-move drag follows.
---btn1 is Decline. The seat is named once, by the badge.
---@param d table Decision data: context = {unit_id, card_name, entries}
function UI_Decision._show_command_beast(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local empty_text = "COMMAND BEAST — no Beast ally is within 6 inches."
    if #entries == 0 then
        _hide_swift_reaction_panel()
        _show_hud_prompt(empty_text, "Decline", nil)
        return
    end
    _show_pick_prompt(
        "COMMAND BEAST — a basic or elite Beast ally within 6 inches may move",
        empty_text,
        "Decline",
        "PICK A BEAST",
        entries,
        "command_beast"
    )
end

---Map a target-slot option list onto the card-pick panel's entry shape.
---The panel resolves `entry.name` as the VALUE and `entry.label` as the button
---text (ui.lua:2356-2379); the separation exists because a decorative label
---used to leak into the resolved card_name. Slot options are authored as
---{ value, label } because "name" is wrong for a mode string, so translate.
---@param options table[] {value, label}
---@return table[] entries {name, label}
local function _slot_entries(options)
    local entries = {}
    for _, opt in ipairs(options or {}) do
        if type(opt) == "table" then
            table.insert(entries, { name = opt.value, label = opt.label or opt.value })
        else
            table.insert(entries, { name = opt, label = opt })
        end
    end
    return entries
end

---Owner fix 2026-12-08: " (1 option)" / " (N options)" for a slot prompt
---(it read "(1 options)" on Fervor's amount).
---@param n integer
---@return string
function UI_Decision._option_count_text(n)
    return " (" .. tostring(n) .. ((n == 1) and " option)" or " options)")
end

---HUD prompt + card-pick panel for a MODE slot of the S29 answer protocol.
---A mode slot is a fixed option list authored on the def -- Rites of Healing's
---"single" / "multi", which its resolver reads out of targets[1]. Two-option
---modes could use the HUD button pair instead (Call Spellbound does), but the
---panel is used for every arity so one branch serves 2 options and 6 alike,
---and the answer always arrives on the same key.
---@param d table
function UI_Decision._show_spell_slot_mode(d)
    local ctx = d.context or {}
    local entries = _slot_entries(ctx.options)
    _show_pick_prompt(
        _compelled_text(ctx, (ctx.prompt or ctx.card_name or "CHOOSE") .. UI_Decision._option_count_text(#entries)),
        (ctx.prompt or ctx.card_name or "CHOOSE") .. " — no option is available.",
        "Cancel",
        "CHOOSE ONE",
        entries,
        "action_select_spell_slot_mode",
        ctx.mandatory
    )
end

---HUD prompt + card-pick panel for an ITEM slot of the S29 answer protocol.
---An item slot enumerates the attachments carried by a unit picked in an
---EARLIER slot -- Shatter's targets[2], whose whole branch (spells.lua:1693)
---had never once run from a seat because nothing supplied it.
---@param d table
function UI_Decision._show_spell_slot_item(d)
    local ctx = d.context or {}
    local entries = _slot_entries(ctx.options)
    local bearer = ctx.unit_id and State.units and State.units[ctx.unit_id]
    local whose = (bearer and bearer.card_name) and (" on " .. bearer.card_name) or ""
    _show_pick_prompt(
        _compelled_text(ctx, (ctx.prompt or ctx.card_name or "CHOOSE ITEM") .. whose .. " (" .. #entries .. ")"),
        (ctx.prompt or ctx.card_name or "CHOOSE ITEM") .. " — nothing equipped to destroy.",
        "Cancel",
        "PICK AN ITEM",
        entries,
        "action_select_spell_slot_item",
        ctx.mandatory
    )
end

---HUD prompt + card-pick panel for a CARD_NAME slot of the answer protocol
---(S31 Stage A -- the fourth slot kind, after unit / mode / item).
---
---A card_name slot enumerates a PILE -- deck, hand or discard, of either seat
---(`source` / `source_owner`) -- de-duplicates it, filters it (`card_filter`),
---and offers the surviving NAMES. It is also the kind a slot with an explicit
---`options` list uses when the choice is "one of the cards an earlier slot
---already named", so this renderer must not assume the options came from a
---pile: it renders ctx.options verbatim, exactly like the mode and item
---branches above, and knows nothing about where the walk got them.
---
---🔴 THIS FUNCTION'S POSITION IN THE FILE IS LOAD-BEARING, for the same reason
---_show_runefold_pick's docstring below records: `_show_pick_prompt` and
---`_slot_entries` are file-locals declared just above, so a definition moved
---ahead of either one captures nil and dies at click time, not at load.
---
---The PAGINATING panel, never the 6-slot discard picker: a deck is 30 cards
---and a hand can legitimately hold more than six distinct names, and a
---truncated legal choice is a correctness bug (G4) -- the same reason Echo of
---Sarstan and Runefold Acquisition use this panel.
---
---ctx.card_name is the SPELL's name, NOT the card being picked -- the mode and
---item branches carry it the same way, and it is only a fallback label here
---because a shipped def always authors `prompt`. The empty-list text is a
---BACKSTOP: the walk aborts (or, for an `optional` slot, skips) before raising
---over an empty option list, so a seat should never see it.
---@param d table Decision data: context = {card_name, prompt, options}
function UI_Decision._show_spell_slot_card_name(d)
    local ctx = d.context or {}
    local entries = _slot_entries(ctx.options)
    local head = ctx.prompt or ((ctx.card_name or "CHOOSE") .. " — name a card")
    _show_pick_prompt(
        _compelled_text(ctx, head .. " (" .. #entries .. ")"),
        head .. " — no card is available to name.",
        "Cancel",
        "PICK A CARD",
        entries,
        "action_select_spell_slot_card_name",
        ctx.mandatory
    )
end

---HUD prompt for a POSITION slot of the answer protocol (S34 Stage H -- the
---fifth slot kind). The answer is a board point supplied by dragging the
---ANCHOR unit's standee (main.lua's drop door, under
---Phases._action_mode == "spell_pick_position"), so there is no panel and no
---per-slot buttons: one line of text naming WHICH standee to drag, plus the
---Cancel.
---
---ctx.mandatory suppresses the Cancel (the engine's re-raise in the walk is
---what enforces "must answer", not a missing row in DECISION_BTN_CHOICES),
---spelled as an `if`: `ctx.mandatory and nil or "Cancel"` evaluates to
---"Cancel" in BOTH cases, the trap _show_action_select_spell_target
---documents at its own suppression. The compelled prompt keeps the
---_compelled_text disclosure so a buttonless HUD reads as a rule, not a
---broken panel.
---
---ctx.card_name stays the SPELL's CARD_DB key (only a fallback label here --
---a shipped def always authors `prompt`); ctx.unit_id is the anchor, and a
---missing anchor entry degrades to "the unit" rather than throwing -- the
---prompt is raised only after the walk verified the anchor, so reaching the
---fallback means the unit died between raise and render.
---
---ctx.free (S35 Stage D1) marks the FREE variant: no anchor exists and the
---drag instruction names the engine-spawned target marker instead.
---@param d table Decision data: context = {card_name, prompt, unit_id?, free?, mandatory?}
function UI_Decision._show_spell_slot_position(d)
    local ctx = d.context or {}
    local unit = ctx.unit_id and State.units and State.units[ctx.unit_id]
    local who = (unit and unit.card_name) or "the unit"
    -- S35 Stage D1: the FREE variant has no anchor unit at all -- the thing
    -- to drag is the engine-spawned target marker (phases.lua's free fork
    -- sets context.free and no unit_id).
    if ctx.free then
        who = "the target marker"
    end
    local cancel_label = "Cancel"
    if ctx.mandatory then
        cancel_label = nil
    end
    -- S99 F4: a slot may say what its drag marks (Answer the Call: the ally
    -- is dragged, a unit from the hand arrives). Default: the destination.
    local goal = (type(ctx.drag_goal) == "string" and ctx.drag_goal ~= "") and ctx.drag_goal or "to the destination"
    local text = (ctx.prompt or ctx.card_name or "spell") .. " — drag " .. who .. " " .. goal
    -- S179: Answer the Call's own-standee drag (Spells.unit_drag: armed for a
    -- human seat only). The new unit is named -- this panel is the seat's own
    -- online (_prompt_visibility_color) -- and the ally by its card. One drag
    -- instruction; the seat is the badge's.
    local rd = Spells and Spells.unit_drag and Spells.unit_drag(d)
    if rd then
        local spell = ctx.card_name or "the spell"
        -- S179 fix round (P-B): the ring is the deployment ring (the new base
        -- must REACH it, rim to rim) -- not where the centre goes.
        if not rd.ally_id then
            -- S180: a FREE slot (Dimension Breach; Mind Harvest, at the
            -- opponent's seat, whose card it is): no anchor, no ring -- the
            -- point rule is the def's. Armed only with an idle model to drag.
            -- A compelled slot keeps its "cannot be declined" clause below.
            text = spell .. " — drag " .. tostring(rd.card_name) .. " from your tray to where it arrives"
        elseif rd.standee_guid then
            text = spell
                .. " — drag "
                .. tostring(rd.card_name)
                .. " from your tray next to "
                .. who
                .. ": its base must reach inside the green ring"
        else
            text = spell
                .. " — drag the target marker to where "
                .. tostring(rd.card_name)
                .. " arrives next to "
                .. who
                .. ": its base must reach inside the green ring"
        end
    end
    _show_hud_prompt(_compelled_text(ctx, text), cancel_label, nil)
    -- The skill-position sibling's explicit hides: the drag is the only
    -- affordance, so no second skill or relic can fire mid-pick.
    UI.setAttribute("engineSkills", "active", "false")
    UI.setAttribute("engineActiveRelics", "active", "false")
end

---HUD prompt + card-pick panel for a NUMBER slot of the answer protocol
---(S34 Stage G -- the seventh slot kind, after unit / mode / item /
---card_name / position / roll). One button per legal amount, on the SHARED
---paginating panel -- the walk has already resolved [min..max] into
---ctx.options as { value = <number>, label = tostring(n) } pairs, so this
---renderer is the mode branch's shape verbatim and knows nothing about the
---range.
---
---🔴 THE VALUE STAYS A NUMBER END TO END, and that is the seam that can
---silently break. `_slot_entries` maps value -> entry.name, the panel keeps
---entry.name in `_card_pick_values` (raw Lua values -- no XML round-trip),
---and a slot click resolves `{ card_name = <the number> }`, which is what
---`Phases._prompt_spell_slot_choice`'s `valid` set keys. A renderer that
---ever routed the value through an XML attribute would resolve the STRING
---"3", miss valid[3], and land every pick on the cancel path with nothing
---printed but the amber re-prompt line. Pinned end to end in
---spec/s34_roll_number_defs_spec.lua.
---
---🔴 POSITION IN THE FILE IS LOAD-BEARING, same as its siblings:
---`_show_pick_prompt` and `_slot_entries` are file-locals declared above, so
---a definition moved ahead of either captures nil and dies at click time.
---
---ctx.card_name stays the SPELL's CARD_DB key (a fallback label only -- a
---shipped def always authors `prompt`); the empty-list text is a BACKSTOP,
---since the walk aborts (or skips an optional slot) on an empty range before
---raising.
---@param d table Decision data: context = {card_name, prompt, options, mandatory?}
function UI_Decision._show_spell_slot_number(d)
    local ctx = d.context or {}
    local entries = _slot_entries(ctx.options)
    _show_pick_prompt(
        _compelled_text(
            ctx,
            (ctx.prompt or ctx.card_name or "CHOOSE AN AMOUNT") .. UI_Decision._option_count_text(#entries)
        ),
        (ctx.prompt or ctx.card_name or "CHOOSE AN AMOUNT") .. " — no amount is available.",
        "Cancel",
        "CHOOSE AMOUNT",
        entries,
        "action_select_spell_slot_number",
        ctx.mandatory
    )
end

---Concurrent triggers, the SIDE prompt (S66 / G3, game_rules.md section
---14.4): "different owners -> the initiative player chooses WHICH PLAYER
---resolves ALL their effects first". Raised at the initiative seat by
---Events._choose_concurrent_order with both sides' trigger labels. btn1 =
---the initiative seat's own triggers first, btn2 = the opponent's; the
---choices are remapped from the live holder exactly as end_phase_claim_order
---does. The badge names the seat (C#7): the sentence carries no "Player N:"
---and no colour.
---@param d table
function UI_Decision._show_concurrent_trigger_side(d)
    local ctx = d.context or {}
    local init_pk = ctx.initiative_player or d.player_key or State.initiative or "player1"
    local other_pk = init_pk == "player1" and "player2" or "player1"
    DECISION_BTN_CHOICES.concurrent_trigger_side = { init_pk, other_pk }
    local mine, theirs = {}, {}
    for _, side in ipairs(ctx.sides or {}) do
        local into = (side.player_key == init_pk) and mine or theirs
        for _, label in ipairs(side.labels or {}) do
            into[#into + 1] = label
        end
    end
    local function list(t)
        if #t == 0 then
            return "none"
        end
        return table.concat(t, ", ")
    end
    -- Measured live (S66): the panel holds about a hundred characters and a
    -- button about ten, so "Opponent's first" wrapped and the two labels ran
    -- off the panel. The HUD carries the short question; the full lists go to
    -- the chat, where nothing is cut.
    if printToAll then
        printToAll(
            "Concurrent triggers — yours: " .. list(mine) .. " | theirs: " .. list(theirs),
            { r = 1, g = 0.85, b = 0.5 }
        )
    end
    _show_hud_prompt(
        "TRIGGERS — which side resolves first? Yours: " .. list(mine) .. ". Theirs: " .. list(theirs) .. ".",
        "Mine first",
        "Theirs first"
    )
end

---S290 (December 2026 FAQ p51, DEATH THROES + BACK FOR MORE / IHRENIV + LIENA,
---WHO DREAMS: the player with initiative determines which player's effect
---resolves first): one defeat triggered the asking seat's `own_effect` and the
---other seat's `other_effect`. btn1 = the asking seat's first, btn2 = the other
---seat's (today's order); remapped from the decision's seat. The badge names the
---seat; the text names the effects. Nothing goes to the public chat: the own
---effect is a card in the seat's hand.
---@param d table
function UI_Decision._show_defeat_effect_order(d)
    local ctx = d.context or {}
    local mine_pk = d.player_key or State.initiative or "player1"
    local other_pk = mine_pk == "player1" and "player2" or "player1"
    DECISION_BTN_CHOICES.defeat_effect_order = { mine_pk, other_pk }
    -- S290 fix round: within the panel's ~100 characters (measured live, S66): the two effects and the choice
    _show_hud_prompt(
        "ORDER — which resolves first: your "
            .. tostring(ctx.own_effect or "effect")
            .. " or the opponent's "
            .. tostring(ctx.other_effect or "effect")
            .. "?",
        "Mine first",
        "Theirs first"
    )
end

---Concurrent triggers, the ORDER prompt (S66 / G3): "same owner -> owner
---chooses resolution order". One pick per step through the paginating
---card-pick panel (one slot per trigger still unordered; the click resolves
---{ card_name = <trigger key> }), repeated by the engine until one trigger is
---left. The HUD button keeps the default order for the rest.
---@param d table
function UI_Decision._show_concurrent_trigger_order(d)
    local ctx = d.context or {}
    local entries = _slot_entries(ctx.options)
    -- S219 (L3): `step` / `steps` count the PICKS (n - 1 for n triggers: the last one needs no pick), so two
    -- entries read "(1 of 1)", which looked like one entry. Name the entries; the pick count only when it is > 1.
    local n = #(type(ctx.options) == "table" and ctx.options or {})
    local steps = tonumber(ctx.steps) or 1
    local which = "choose which of these " .. tostring(n) .. " resolves next"
    if steps > 1 then
        which = which .. " (choice " .. tostring(ctx.step or 1) .. " of " .. tostring(steps) .. ")"
    end
    _show_pick_prompt(
        "CONCURRENT TRIGGERS — " .. which .. "; the rest follow.",
        "CONCURRENT TRIGGERS — nothing left to order.",
        "Default order",
        "RESOLVE NEXT",
        entries,
        "concurrent_trigger_order",
        false
    )
end

---HUD prompt + card-pick panel for Runefold Acquisition (S28 Stage E). Raised
---from the engineLegacies HUD button during the active player's own
---activation: play a basic or elite spell out of your OWN discard pile for its
---normal cost + 1 echo, then banish it.
---
---Lives in this block, away from the other action-flow pickers, only because
---`_show_pick_prompt` is a file-local declared a few functions above — the
---empty-list repaint it provides is exactly what this prompt needs, since the
---engine gate can rule out every entry between the raise and the render.
---
---The PAGINATING picker, not the discard picker (G4). A discard pile can hold
---more than six distinct basic/elite spells, and a truncated legal choice is a
---correctness bug. A discard pile is public information, so unlike Echo of
---Sarstan this panel leaks nothing — it uses the shared panel purely for the
---pagination.
---
---Decline via the HUD button (DECISION_BTN_CHOICES.runefold_pick); a slot click
---resolves { card_name = ... }. Either way nothing is spent: the engine gate
---(Legacies.can_play_runefold) runs before any echo moves, and a card needing a
---target follows up with the normal action_select_spell_target picker.
---@param d table Decision data: context = {unit_id, entries}
function UI_Decision._show_runefold_pick(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}

    _show_pick_prompt(
        "RUNEFOLD ACQUISITION — cast a spell from your discard for +1 echo (" .. #entries .. " playable)",
        "RUNEFOLD ACQUISITION — no spell in your discard can be cast right now.",
        "Cancel",
        "PLAY FROM DISCARD",
        entries,
        "runefold_pick"
    )
end

---HUD prompt for Warding Insight (S24 Stage 8). Raised when one of your
---spells resolves: look at the top card of your deck and optionally put it on
---the bottom. Structurally identical to Death's Whisper -- two buttons, no
---picker -- and resolved the same way, via DECISION_BTN_CHOICES.warding_insight
---(table envelopes; the engine callback tests choice.place).
---
---ctx.card is re-read by the decision's own revalidate on every promotion, and
---the engine refuses to rotate the deck unless the card still on top is the
---one this prompt displayed, so the name shown here is the name that moves.
---@param d table Decision data: context = {card}
function UI_Decision._show_warding_insight(d)
    local ctx = d.context or {}
    local card = ctx.card or "?"

    _show_hud_prompt("WARDING INSIGHT — top card: " .. card .. " — place on bottom?", "Bottom", "Keep on top")
end

---HUD prompt for Molech's Augury (S24 Stage 8). Reveal the top card of your
---deck; if it is a spell the engine draws it with no prompt, otherwise this
---asks whether to discard it or leave it on top. A Death's Whisper clone --
---two buttons, no picker -- resolved via DECISION_BTN_CHOICES.molechs_augury
---(table envelopes; the engine callback tests choice.place).
---
---REACHABLE. This slot used to carry a NAMED BLOCKER notice saying the prompt
---could not be reached in a real game, because the only emitter of
---`on_spell_played_from_discard` was Legacies.play_runefold_spell and that
---function had zero callers. Both halves of that have since been closed: S24
---Stage 9 gave Spell Recall (Ring of Time) its own gated fire, and S28 Stage E
---wired Runefold Acquisition to a seat through the engineLegacies panel
---(UI_Decision._show_runefold_pick -> Phases._prompt_runefold_pick ->
---Legacies.play_runefold_spell). Both routes now land here.
---@param d table Decision data: context = {card}
function UI_Decision._show_molechs_augury(d)
    local ctx = d.context or {}
    local card = ctx.card or "?"

    _show_hud_prompt("MOLECH'S AUGURY — top card: " .. card .. " — discard it?", "Discard", "Keep on top")
end

---HUD prompt for Chaotic Impulse (S24 Stage 8). Raised on the defeat path --
---a defeated unit is about to enter this player's discard pile -- revealing
---the top card of their deck: if it is a spell they may play it for free,
---otherwise it is discarded. Two buttons, no picker, resolved via
---DECISION_BTN_CHOICES.chaotic_impulse (table envelopes; the engine callback
---tests choice.play).
---
---NO TARGET COLLECTION HERE. A HUD button can never fill choice.targets, so
---wiring a bare yes/no would cast every targeted spell at nothing. "Play"
---instead hands off to the EXISTING action_select_spell_target picker via
---Phases._prompt_spell_target inside the engine callback (the Liastrum
---Transmuter precedent), and UI_Decision.show already renders that.
---@param d table Decision data: context = {card}
function UI_Decision._show_chaotic_impulse(d)
    local ctx = d.context or {}
    local card = ctx.card or "?"

    -- S131: the prompt said "play it free?" / "Discard", both overridden. July
    -- 2026 FAQ p20 EFFIGY OF CHAOS: "do I still need to spend echo to play it?
    -- A: Yes."; owner ruling 2026-11-15 (S126): a spell not played stays on top
    -- of the deck.
    _show_hud_prompt(
        "CHAOTIC IMPULSE — revealed " .. card .. " — pay its echo and play it? (Keep leaves it on top of your deck)",
        "Play",
        "Keep on top"
    )
end

---HUD prompt + card-pick panel for Soul Tethering step 1 of 3 (S24 Stage 8):
---which basic Fallen unit card to discard from hand. Raised on
---on_activation_start. Steps 2 and 3 (which ally, which ability) are their own
---decision types below -- the pre-sweep single composite decision was the
---freeze this stage fixed.
---
---All three steps render on the SHARED card-pick panel (G4) rather than
---standing up a picker or painting unit-target buttons for the ally step:
---ctx.entries is always a ready-made {label, name} array, and the panel
---resolves { card_name = entry.name } for all three. Decline via the HUD
---button at any step; every exit chains back through the engine's single
---`resume` -- on the production (async) arm, since S71, the start drain's
---`done`, after which _action_activate's on_done raises the activation
---prompt exactly once; on a bare fire the re-raise of the skipped menu.
---@param d table Decision data: context = {discardable, allies, entries}
function UI_Decision._show_soul_tethering(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}

    _show_pick_prompt(
        "SOUL TETHERING — discard a basic Fallen unit card to copy one of its abilities?",
        "SOUL TETHERING — no basic Fallen unit card in hand.",
        "Decline",
        "DISCARD A CARD",
        entries,
        "soul_tethering"
    )
end

---HUD prompt + card-pick panel for Soul Tethering step 2 of 3: which ally
---receives the copied ability. ctx.entries is { label = card_name,
---name = unit_id } -- unit ids ride in `name`, same convention as Dreadful
---Command. See _show_soul_tethering for the shape of the chain.
---@param d table Decision data: context = {card_name, allies, entries}
function UI_Decision._show_soul_tethering_ally(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local card_name = ctx.card_name or "the discarded card"

    _show_pick_prompt(
        "SOUL TETHERING — which ally gains an ability from " .. card_name .. "?",
        "SOUL TETHERING — no ally can receive an ability from " .. card_name .. ".",
        "Decline",
        "PICK AN ALLY",
        entries,
        "soul_tethering_ally"
    )
end

---HUD prompt + card-pick panel for Soul Tethering step 3 of 3: which of the
---discarded card's abilities to copy onto the chosen ally. ctx.entries is
---{ label = skill_name, name = skill_name }. See _show_soul_tethering for the
---shape of the chain.
---@param d table Decision data: context = {card_name, ally_id, skills, entries}
function UI_Decision._show_soul_tethering_skill(d)
    local ctx = d.context or {}
    local entries = ctx.entries or {}
    local card_name = ctx.card_name or "?"

    local ally = ctx.ally_id and State.units[ctx.ally_id]
    local ally_label = (ally and ally.card_name) or ctx.ally_id or "the ally"

    _show_pick_prompt(
        "SOUL TETHERING — which ability of " .. card_name .. " does " .. ally_label .. " copy?",
        "SOUL TETHERING — " .. card_name .. " has no ability to copy.",
        "Decline",
        "PICK AN ABILITY",
        entries,
        "soul_tethering_skill"
    )
end

---HUD prompt + popup for the pull_decision (Phase 2H-50 §60 follow-up).
---Shares the engineKnockback panel with knockback_decision; title is set
---to "PULL" and Decline + 1..N buttons let the player pick any distance
---0..N inches. Resolves with an integer that the engine callback feeds
---to Movement.force_pull.
---@param d table Decision data: context = {bearer_id, target_id, max_inches}
function UI_Decision._show_pull_decision(d)
    local ctx = d.context or {}
    local max_inches = ctx.max_inches or 0

    local bearer = ctx.bearer_id and State.units[ctx.bearer_id]
    local bearer_label = (bearer and bearer.card_name) or ctx.bearer_id or "?"

    local target = ctx.target_id and State.units[ctx.target_id]
    local target_label = (target and target.card_name) or ctx.target_id or "?"

    _show_hud_prompt(
        "Pull: "
            .. bearer_label
            .. " may pull "
            .. target_label
            .. " up to "
            .. tostring(max_inches)
            .. '" — pick a distance or Decline',
        nil,
        nil
    )
    UI_Decision._show_knockback_panel(max_inches, "PULL")
end

---HUD prompt + popup for the knockback_decision (Phase 2H-50 §60). Painted
---when the engine raises a knockback_decision pending_decision from the
---generic Knockback handler (EffectRegistry._register_knockback_generic).
---@param d table Decision data: context = {attacker_id, target_id, max_inches}
function UI_Decision._show_knockback_decision(d)
    local ctx = d.context or {}
    local max_inches = ctx.max_inches or 1

    local attacker = ctx.attacker_id and State.units[ctx.attacker_id]
    local attacker_label = (attacker and attacker.card_name) or ctx.attacker_id or "?"
    local target = ctx.target_id and State.units[ctx.target_id]
    local target_label = (target and target.card_name) or ctx.target_id or "?"

    -- S35 fix round CS-1 (RULED): the decision CONTEXT keeps the TRUE
    -- uncapped X — the scripted/bot door may push the full damage — but the
    -- panel physically stops at KNOCKBACK_MAX_INCHES buttons
    -- (_show_knockback_panel clamps), so the TEXT beside them must print the
    -- capped number or a player reads 'up to 7"' beside buttons that stop at
    -- 5 (Thunderous Devastation's X = damage regularly exceeds 5). When
    -- capped, say so explicitly here AND once in chat. Extending the panel
    -- to damage-sized ranges is a register row.
    local shown_inches = max_inches
    local cap_note = ""
    if max_inches > KNOCKBACK_MAX_INCHES then
        shown_inches = KNOCKBACK_MAX_INCHES
        cap_note = " (panel caps at "
            .. tostring(KNOCKBACK_MAX_INCHES)
            .. '"; damage was '
            .. tostring(max_inches)
            .. ")"
        if printToAll then
            printToAll(
                "[Knockback] "
                    .. attacker_label
                    .. " may push "
                    .. target_label
                    .. " up to "
                    .. tostring(KNOCKBACK_MAX_INCHES)
                    .. '" — panel caps at '
                    .. tostring(KNOCKBACK_MAX_INCHES)
                    .. '"; damage was '
                    .. tostring(max_inches)
                    .. ".",
                { r = 1, g = 0.9, b = 0.5 }
            )
        end
    end

    -- A unit with both Knockback and Pull (Momentum Weaver) gets two prompts on a
    -- ranged hit: the push here, before the damage, and the pull after it. With
    -- nothing said, the first prompt read as "it only lets me knock back" (owner,
    -- 2026-12-03). Two abilities at two moments, so no either/or switch: say that
    -- the second prompt is coming. Nil-safe: specs load this file without the registry.
    local also_pull = EffectRegistry ~= nil
        and EffectRegistry.has_skill ~= nil
        and ctx.attacker_id ~= nil
        and (EffectRegistry.has_skill(ctx.attacker_id, "Pull") or false) ~= false
    local pull_note = ""
    if also_pull then
        pull_note = ". This unit also has Pull: on a ranged hit you are asked about the pull right after this"
    end

    _show_hud_prompt(
        "Knockback: "
            .. attacker_label
            .. " may push "
            .. target_label
            .. " up to "
            .. tostring(shown_inches)
            .. '"'
            .. cap_note
            .. " — pick a distance or Decline"
            .. pull_note,
        nil,
        nil
    )
    UI_Decision._show_knockback_panel(max_inches, also_pull and "KNOCKBACK (Pull is asked after)" or nil)
end

---S93 (Stage 3 M6, ruling M6-ctl-3): the distance a knockback / pull answer
---may move, for EVERY seat. The answer is a number or `{ distance = N }`;
---anything else, NaN or a negative reads 0 (no move), and an answer above
---the decision's own `max_inches` is clamped to it -- the HUD only paints
---0..5, but a scripted / bot / auto-resolver answer reaches the callback
---directly and used to pass 7 through to a "up to 3" push. Whole or fractional
---answers inside the range pass unchanged.
---@param choice any
---@param max_inches number|nil
---@return number
local function _forced_distance(choice, max_inches)
    local n = nil
    if type(choice) == "number" then
        n = choice
    elseif type(choice) == "table" and type(choice.distance) == "number" then
        n = choice.distance
    end
    local cap = tonumber(max_inches) or 0
    if n == nil or n ~= n or cap ~= cap or n <= 0 or cap <= 0 then
        return 0
    end
    if n > cap then
        return cap
    end
    return n
end

---Public entry point for engine code to raise a Knockback prompt. Wraps
---State.set_pending_decision with the standard {type=knockback_decision}
---shape and stashes the on_resolve callback in the decision's `callback`
---so State.resolve_decision routes the picked distance back. The chosen
---value is `0` for Decline or `1..max_inches` for a push distance.
---
---2026-08-03 second re-audit Item 2: this raiser runs as a continuation
---under MULTIPLE advance-on-failure drains (actions.lua's shared
---_fire_pre_damage, used by every main/granted/fang attack, AND
---Combat.resolve_retaliation's own on_attack_hit_pre_damage drain), and its
---completion (opts.on_resolve, which the caller's continuation threads into
---done()) is reachable ONLY from inside this decision's callback -- the
---exact defer-pattern shape as Persist / Protection / Distract. Without
---on_refused, a render failure (hook throw, or UI_Decision.show finding no
---branch) drops the decision silently and done() never fires -- MEASURED:
---a retaliation's damage never applies (target HP 20 -> 20) because the
---drain stalls on this exact continuation. on_refused resolves with
---distance 0 (no knockback), which is registry.lua's own "nothing to push"
---value -- the safe default for "the push could not be offered".
---@param opts table {attacker_id, target_id, max_inches, on_resolve}
function UI_Decision.show_knockback_prompt(opts)
    opts = opts or {}
    local attacker = opts.attacker_id and State.units[opts.attacker_id]
    local owner = (attacker and attacker.owner) or State.active_player
    State.set_pending_decision({
        type = "knockback_decision",
        player_key = owner,
        unit_id = opts.attacker_id,
        context = {
            attacker_id = opts.attacker_id,
            target_id = opts.target_id,
            max_inches = opts.max_inches or 1,
            -- S93 (M6 fix round #5): the hit that lands AFTER this push, when
            -- the raiser knows it (Knockback: before damage). Read by the bot
            -- only; the HUD does not show it.
            pending_damage = opts.pending_damage,
            pending_result = opts.pending_result,
        },
        -- 2026-08-04 sweep Item 5: guard against a caller that omitted
        -- on_resolve -- both production callers pass it, so this is defense
        -- in depth. Without the guard, a missing on_resolve makes this throw
        -- inside state.lua's own pcall around on_refused: it never escapes,
        -- but it silently reverts to the pre-fix stall (a beacon only, no
        -- advance) instead of a clean no-op.
        on_refused = function()
            if opts.on_resolve then
                opts.on_resolve(0)
            end
        end,
        callback = function(choice)
            -- UI delivers an integer 0..N via onKnockbackBtnNClick.
            -- Tests using _decision_auto_resolver may pass a bare integer
            -- or a table {distance=N}. S93 (M6-ctl-3): clamped to
            -- 0..max_inches here, for every seat.
            local distance = _forced_distance(choice, opts.max_inches or 1)
            -- Guarded like the on_refused branch above. A bare call here would
            -- throw on a caller that omitted on_resolve; State.resolve_decision
            -- pcalls the callback, so it would be swallowed as "[decision
            -- callback failed]" and the continuation drain would stall with
            -- done() never called -- the exact pre-fix stall, moved from the
            -- rare branch to the common one. NOT an assert at the top of the
            -- wrapper: these wrappers are called FROM continuations, so a throw
            -- there crosses the drain's pcall and triggers advance-on-failure.
            if opts.on_resolve then
                opts.on_resolve(distance)
            end
        end,
    })
end

---Public entry point for engine code to raise a Pull prompt. Mirrors
---show_knockback_prompt: shares the engineKnockback panel (with PULL
---title) and resolves with an integer distance 0..max_inches. The
---`standoff` argument is stashed in context so the engine callback can
---thread it into Movement.force_pull (which caps the pull so the
---standee ends rim-to-rim plus a small visual gap instead of overlapping
---the bearer's base; since S62 / CA-17 the pull also STOPS on the first
---obstacle in the line -- the panel is unchanged, the engine clips and
---prints the stopped distance).
---
---2026-08-03 second re-audit Item 2: same defer-pattern shape and same
---on_refused fix as show_knockback_prompt above -- this raiser runs as a
---continuation under actions.lua's on_attack_resolved drain (all three
---attack-initiation call sites: perform_attack, _resolve_free_attack, the
---Fang path), and its completion is reachable only from inside this
---decision's callback. on_refused resolves with distance 0 (no pull),
---mirroring templates.lua's _do_pull_prompt callback, where distance <= 0
---already means "no movement" (Movement.force_pull is skipped entirely).
---@param opts table {bearer_id, target_id, max_inches, standoff, on_resolve}
function UI_Decision.show_pull_prompt(opts)
    opts = opts or {}
    local bearer = opts.bearer_id and State.units[opts.bearer_id]
    local owner = (bearer and bearer.owner) or State.active_player
    State.set_pending_decision({
        type = "pull_decision",
        player_key = owner,
        unit_id = opts.bearer_id,
        context = {
            bearer_id = opts.bearer_id,
            target_id = opts.target_id,
            max_inches = opts.max_inches or 1,
            standoff = opts.standoff,
        },
        -- 2026-08-04 sweep Item 5: same nil guard as show_knockback_prompt
        -- above -- see its comment for why.
        on_refused = function()
            if opts.on_resolve then
                opts.on_resolve(0)
            end
        end,
        callback = function(choice)
            -- S93 (M6-ctl-3): clamped to 0..max_inches, as the knockback above.
            local distance = _forced_distance(choice, opts.max_inches or 1)
            -- Guarded like the on_refused branch above. A bare call here would
            -- throw on a caller that omitted on_resolve; State.resolve_decision
            -- pcalls the callback, so it would be swallowed as "[decision
            -- callback failed]" and the continuation drain would stall with
            -- done() never called -- the exact pre-fix stall, moved from the
            -- rare branch to the common one. NOT an assert at the top of the
            -- wrapper: these wrappers are called FROM continuations, so a throw
            -- there crosses the drain's pcall and triggers advance-on-failure.
            if opts.on_resolve then
                opts.on_resolve(distance)
            end
        end,
    })
end

---Name a unit for a prompt line: its printed card name, falling back to the
---raw unit id (a seeded/test unit may have neither, and a nil here would
---concatenate-error inside a decision drain's pcall and swallow the prompt).
---@param unit_id string|nil
---@return string|nil nil when there is no such unit at all
local function _unit_label(unit_id)
    if type(unit_id) ~= "string" then
        return nil
    end
    local unit = State.units and State.units[unit_id]
    if not unit then
        return nil
    end
    return unit.card_name or unit_id
end

---Summarise an inbound-damage trigger for the swift_reaction headline.
---
---The defender is being asked to spend 3-4 echo and a card on this, so the
---three facts that decide it -- WHO is about to be hit, for HOW MUCH, and by
---WHOM -- have to be on the line. Every one of them is already in the context
---combat.lua hands the window (target_id / amount / source_unit_id); before
---S28 Wave 1 the prompt printed the internal window id instead and none of
---them reached the seat.
---
---Degrades one clause at a time rather than all at once: a missing attacker
---(splash, a spell, an environmental source) drops the "from ..." tail and
---keeps the victim and the amount.
---@param trigger table Decision context.trigger_context
---@return string
local function _damage_window_label(trigger)
    trigger = trigger or {}
    local victim = _unit_label(trigger.target_id) or "an ally"
    local amount = tonumber(trigger.amount)
    local label = (amount and tostring(amount) or "?") .. " damage to " .. victim
    local attacker = _unit_label(trigger.source_unit_id)
    if attacker then
        label = label .. " from " .. attacker
    end
    return label
end

---Summarise an enemy-defeat trigger for the swift_reaction headline.
---
---S32 Stage B, added in the same change that converted the `enemy_defeated`
---emitter -- which is the rule the `else` arm below states and this is the first
---card to honour. Without it the responder is asked to spend 2 echo and a card
---under the headline `SWIFT REACTION — enemy_defeated (1 available)`.
---
---⚠️ `_unit_label` FIRST, `trigger.card_name` AS THE FALLBACK, and both arms are
---live. The dying unit is still in `State.units` while this window is open
---(combat.lua removes it at the end of `_after_defeat_window`, on the far side
---of this prompt), so the lookup normally succeeds -- but the payload carries
---the card name independently, and that is what survives if a future emitter
---moves the window after the removal. The killer is the clause that genuinely
---degrades: `killer_id` is nil for an environmental death and resolves to
---nothing when the killer died in the same exchange.
---@param trigger table Decision context.trigger_context
---@return string
local function _defeat_window_label(trigger)
    trigger = trigger or {}
    local victim = _unit_label(trigger.unit_id) or trigger.card_name or "a unit"
    local label = victim .. " defeated"
    local killer = _unit_label(trigger.killer_id)
    if killer then
        label = label .. " by " .. killer
    end
    return label
end

---Summarise a lethal-damage trigger for the swift_reaction headline.
---
---S33 Stage D. Distinct from `_damage_window_label` on purpose even though the
---payloads overlap: this window means "your ally is ABOUT TO DIE", and its one
---card costs a second ally to answer. A line that read like the ordinary
---inbound-damage prompt would understate the only decision the seat gets.
---@param trigger table Decision context.trigger_context
---@return string
local function _lethal_window_label(trigger)
    trigger = trigger or {}
    local victim = _unit_label(trigger.target_id) or "an ally"
    local amount = tonumber(trigger.amount)
    local label = victim .. " would be defeated"
    if amount then
        label = label .. " by " .. tostring(amount) .. " damage"
    end
    return label
end

---Name an attack for the four `perform_attack` windows (S33 Stage E).
---
---One builder, four callers, because all four windows describe the SAME attack
---at four moments and a seat reading them in sequence should recognise it as one
---event. The moment itself is the caller's prefix; this supplies the actors.
---
---Degrades one clause at a time, like its two siblings above: an unresolvable
---attacker drops to "someone", an unresolvable target to "a unit", and a missing
---attack_type simply leaves the noun bare. Every field is optional because a
---replay, a bot or a future emitter may hand over a thinner context than
---actions.lua does, and a headline is never worth a throw.
---@param trigger table Decision context.trigger_context
---@return string attacker
---@return string target
---@return string kind "melee attack" / "ranged attack" / "attack"
local function _attack_window_actors(trigger)
    trigger = trigger or {}
    local attacker = _unit_label(trigger.attacker_id) or _unit_label(trigger.actor_id) or "someone"
    local target = _unit_label(trigger.target_id) or "a unit"
    local kind = "attack"
    if trigger.attack_type == "melee" or trigger.attack_type == "ranged" then
        kind = trigger.attack_type .. " attack"
    end
    return attacker, target, kind
end

---S199 fix round (F8): "; your spells cost 3 more: Disruptor on <unit>" for a
---swift window's prompt when Disruptor raises the seat's prices now
---(Spells.disruptor_reason), else "". The cards are listed without a cost, so
---the reason rides on the count.
---@param d table the decision
---@return string
local function _disruptor_suffix(d)
    if not (Spells and Spells.disruptor_reason and d and d.player_key) then
        return ""
    end
    local ok, why = pcall(Spells.disruptor_reason, d.player_key)
    if ok and type(why) == "string" and why ~= "" then
        return "; " .. why
    end
    return ""
end

---Name the unit whose activation a window is reacting to (S33 Stage C's three
---windows). `unit_id` is the only field those contexts carry.
---@param trigger table Decision context.trigger_context
---@return string
local function _activating_unit_label(trigger)
    trigger = trigger or {}
    return _unit_label(trigger.unit_id) or "a unit"
end

---HUD prompt + popup for the swift_reaction decision (Phase 2H-49). The
---engine raises this when a CPS-aware swift timing window has at least
---one available swift in the responder's hand. The responder picks one
---of the popup buttons or clicks Pass on the HUD.
---@param d table Decision data: context = {window_type, trigger_context, available_swifts}
function UI_Decision._show_swift_reaction(d)
    local ctx = d.context or {}
    local swifts = ctx.available_swifts or {}
    local window_type = ctx.window_type or "?"
    local trigger = ctx.trigger_context or {}

    -- Build a concise trigger summary.
    --
    -- The comment that used to sit here said the `spell_play` window "is the
    -- only one that surfaces in live as of 2H-49 (other windows still hit the
    -- §52 guard fallback), so the summary is tuned for it." S28 Stage A
    -- invalidated exactly that premise: Combat.apply_damage now opens
    -- `damage_about_to_be_dealt` with a continuation, so the window prompts in
    -- a real game -- and the `else` arm below then asked the defender to commit
    -- 3-4 echo and a card under the headline
    --     SWIFT REACTION — damage_about_to_be_dealt (2 available)
    -- with no indication of who was about to be hit, by whom, or for how much.
    -- All three are already in `trigger_context`, which combat.lua seeds with
    -- target_id / amount / source / source_unit_id.
    --
    -- 🔴 S33 STAGE E -- ALL ELEVEN WINDOWS NOW HAVE AN ARM, and the `else` below
    -- is finally unreachable for a shipped window rather than being the common
    -- case. It is KEPT anyway: a future window, a replay carrying an unknown
    -- identifier, or a typo in an emitter still has to print SOMETHING, and the
    -- raw identifier is a better failure than a blank line.
    --
    -- The rule this file has stated since S28 Wave 1 -- each window that
    -- converts gains its arm in the SAME change -- is what these eight are. A
    -- state probe cannot see this: `State.pending_decision` reads perfectly
    -- correct while the seat is looking at
    --     SWIFT REACTION — after_attack_roll (1 available)
    -- and being asked to commit 2 echo and a card to it.
    local trigger_label
    if window_type == "spell_play" then
        local caster = trigger.player_key or "?"
        local card = trigger.card_name or "a spell"
        trigger_label = "P" .. (caster:match("(%d)") or "?") .. " casting " .. card
    elseif window_type == "damage_about_to_be_dealt" or window_type == "damage_suffered" then
        trigger_label = _damage_window_label(trigger)
    elseif window_type == "enemy_defeated" then
        trigger_label = _defeat_window_label(trigger)
    elseif window_type == "ally_lethal_damage" then
        trigger_label = _lethal_window_label(trigger)
    elseif window_type == "attack_declared" then
        local attacker, target, kind = _attack_window_actors(trigger)
        trigger_label = attacker .. " declares a " .. kind .. " on " .. target
        -- S289 (December 2026 FAQ p30): a redirected attack's new target
        if trigger.redirected then
            trigger_label = attacker .. "'s " .. kind .. " is redirected onto " .. target
        end
    elseif window_type == "after_attack_roll" then
        -- The die is the whole subject of this window -- Fortune's Favor
        -- replaces it and Brewing Fate shifts what it needs to beat -- so it
        -- leads, and the actors follow.
        local attacker, target, _ = _attack_window_actors(trigger)
        -- S257: the die that stands. The attacker's seat is asked after the
        -- defender's, whose Fortune's Favor may already have replaced it.
        local die = tonumber(trigger.new_die_value) or tonumber(trigger.die_value)
        trigger_label = attacker .. " rolled " .. (die and tostring(die) or "?") .. " against " .. target
    elseif window_type == "hit_scored" then
        local attacker, target, _ = _attack_window_actors(trigger)
        trigger_label = attacker .. " hit " .. target
        local dmg = trigger.result and tonumber(trigger.result.damage)
        if dmg then
            -- S258: a skill attack's extra damage is added after this window (Smite's +5,
            -- Wild Strike's +2 on a hit); the context carries it so the figure shown is what lands
            dmg = dmg + (tonumber(trigger.extra_damage) or 0) + (tonumber(trigger.hit_extra) or 0)
            trigger_label = trigger_label .. " for " .. tostring(dmg)
        end
    elseif window_type == "action_resolved" then
        -- S57 / CA-39: three 1-AP action kinds reach this window now. Name the
        -- kind the seat is being asked to mirror; the attack text is unchanged.
        local t = trigger or {}
        if t.action_type == "move" then
            local mover = _unit_label(t.actor_id) or "someone"
            trigger_label = mover .. " finished a move"
        elseif t.action_type == "skill" then
            local user = _unit_label(t.actor_id) or "someone"
            trigger_label = user .. " used " .. tostring(t.skill_name or "an ability")
        else
            local attacker, target, kind = _attack_window_actors(trigger)
            trigger_label = attacker .. " finished a " .. kind .. " on " .. target
        end
    elseif window_type == "enemy_activation_start" then
        trigger_label = _activating_unit_label(trigger) .. " is activating"
    elseif window_type == "action_phase_any" then
        -- ⚠️ DELIBERATELY DISTINCT FROM THE LINE ABOVE. These two fire back to
        -- back off the same activation (actions.lua opens them in sequence), so
        -- a responder who passed the first one and is then shown a second
        -- prompt needs to be able to tell that it is a different question.
        trigger_label = "the action phase, during " .. _activating_unit_label(trigger) .. "'s activation"
    elseif window_type == "first_activator_declared" then
        trigger_label = _activating_unit_label(trigger) .. " declared as the round's first activation"
    else
        trigger_label = window_type
    end

    _show_hud_prompt(
        "SWIFT REACTION — " .. trigger_label .. " (" .. #swifts .. " available" .. _disruptor_suffix(d) .. ")",
        nil,
        "Pass"
    )
    -- Reset the popup title explicitly: _show_card_pick_panel (Task B3
    -- piece 1) can leave a custom title painted on engineSwiftReactionTitle
    -- from a previous generic card-pick use of this same panel.
    UI.setAttribute("engineSwiftReactionTitle", "text", "SWIFT REACTION")
    UI_Decision._show_swift_reaction_panel(swifts)
end

---HUD prompt + card panel for the S79 (R-28) quiet-point window: the NON-active
---seat may cast one of its proactive swifts before the active player's menu
---comes up, or Pass. Same panel as `_show_swift_reaction` (a slot click
---resolves `{ card_name }`); the HUD Pass resolves the string "pass"
---(DECISION_BTN_CHOICES), which the window reads as a Pass. The seat is named
---ONCE, by the badge (`d.player_key`); the sentence names the ACTIVE UNIT, whose
---activation this is -- a unit, not a seat, so no "<Color>:" appears in it.
---@param d table context = { unit_id, available_swifts }
function UI_Decision._show_proactive_swift_window(d)
    local ctx = d.context or {}
    local swifts = ctx.available_swifts or {}
    local who = _unit_label(ctx.unit_id) or "the active unit"
    -- S133: the activation-start step (SpellsSwift.offer_activation_start_swifts)
    -- comes BEFORE the unit's "whenever you activate" abilities resolve.
    local when = ("during " .. who .. "'s activation")
    if ctx.step == "activation_start" then
        when = "as " .. who .. " activates, before its activation abilities resolve"
    elseif ctx.step == "after_attack_roll" then
        -- S141 (FAQ p17): after the roll is seen, before the result is scored.
        -- S146: the kind of attack is named ("retaliation", "free hit",
        -- "Overwatch attack", "free attack", "granted attack", "charge attack").
        local kind = type(ctx.attack_kind) == "string" and ctx.attack_kind or "attack"
        when = "after " .. who .. "'s " .. kind .. " roll, before the result"
    elseif ctx.step == "martyrs_blessing" then
        -- S141 (FAQ p34): before Martyr's Blessing heals.
        when = "before " .. (_unit_label(ctx.source_unit_id) or "the defeated unit") .. "'s Martyr's Blessing heals"
    elseif ctx.step == "necromancy" then
        -- S141 (FAQ p36): between Necromancy's pick and its deploy.
        when = "before " .. who .. "'s Necromancy deploys " .. tostring(ctx.card_name or "its unit")
    elseif ctx.step == "enemy_channel" then
        -- S289 (December 2026 FAQ p25, For Hate's Sake): before the enemy channel resolves.
        when = "before " .. tostring(ctx.card_name or "the enemy channel") .. " resolves"
    elseif ctx.step == "charge_declared" then
        -- S289 (same page): a charge is declared, before its move.
        when = "as "
            .. who
            .. " declares a charge on "
            .. (_unit_label(ctx.target_id) or "its target")
            .. ", before it moves"
    end
    _show_hud_prompt(
        "SWIFT SPELL — "
            .. when
            .. ", you may cast a swift spell ("
            .. #swifts
            .. " available"
            .. _disruptor_suffix(d)
            .. ")",
        nil,
        "Pass"
    )
    UI.setAttribute("engineSwiftReactionTitle", "text", "SWIFT SPELL")
    UI_Decision._show_swift_reaction_panel(swifts)
end

---HUD prompt for Everkeep Reliquary swap. Paints Select buttons on the
---physical relic display cards via Bridge.show_relic_display_buttons.
function UI_Decision._show_action_everkeep_reliquary(d)
    local ctx = d.context or {}
    local display = ctx.available_relics or State.relic_display or {}
    if Bridge and Bridge.show_relic_display_buttons and #display > 0 then
        Bridge.show_relic_display_buttons(display)
    end
    -- S133: the mid-attack offer (Actions.everkeep_attack_offers) says so.
    local during = ctx.step == "attack" and " (during the attack, before the roll)" or ""
    _show_hud_prompt(
        "EVERKEEP RELIQUARY" .. during .. " — pick a relic from the display to swap with Everkeep, or Pass",
        nil,
        "Pass"
    )
end

-- ============================================================
-- Turn-order decision handlers (S25 Stage C: D4 / D5)
--
-- Both are the same shape as _show_end_phase_claim_order below, and for the
-- same reason: the rules hand the initiative player a who-goes-first choice at
-- three points in the round (deploy §4.2, action §4.3, end §4.4) and the HUD
-- has one pair of buttons. So the DECISION_BTN_CHOICES entry is rebuilt HERE
-- from the live initiative holder, which makes btn1 always "me" and btn2 always
-- "the opponent" whichever seat is being asked -- rather than baking a
-- player1/player2 order into the static table and getting it backwards half the
-- time.
--
-- Unlike end_phase_claim_order these two are NOT in UI_Decision.show's
-- globally-visible exemption list: claiming relics is a negotiation both
-- players watch, but "who deploys first" is one player's decision at one seat,
-- so it is owned by d.player_key like every other targeted prompt.
-- ============================================================

---Resolve the two seats this prompt offers, in the order the buttons show them.
---@param d table
---@return string init_pk, string other_pk, string init_num, string other_num
local function _turn_order_seats(d)
    local init_pk = (d.context and d.context.initiative_player) or State.initiative or "player1"
    local other_pk = init_pk == "player1" and "player2" or "player1"
    local init_num = init_pk == "player1" and "1" or "2"
    local other_num = other_pk == "player1" and "1" or "2"
    return init_pk, other_pk, init_num, other_num
end

---D4 -- the initiative holder picks who deploys first (`game_rules.md:120`).
---@param d table
function UI_Decision._show_deploy_order(d)
    local init_pk, other_pk, _, other_num = _turn_order_seats(d)
    DECISION_BTN_CHOICES.deploy_order = { { first = init_pk }, { first = other_pk } }
    -- C#7: "Player N holds initiative" named d.player_key -- this prompt is
    -- ALWAYS raised on the initiative holder (phases.lua:4524), so the badge
    -- beside it already said the same "N". Second person keeps the fact.
    -- btn2 keeps its "P2": the other seat is never on the badge.
    _show_hud_prompt(
        "DEPLOY ORDER — you hold initiative: who deploys first?",
        "I deploy first",
        "P" .. other_num .. " deploys first"
    )
end

---D5 -- the initiative holder picks who activates first, or defers
---(`game_rules.md:148`). Deferring IS choosing the opponent to go first, so it
---is the second button rather than a third state -- and the label has to say
---the word "Defer" or a player who has read the rules goes hunting for a third
---button that does not exist.
---@param d table
function UI_Decision._show_action_first_activator(d)
    local init_pk, other_pk, _, other_num = _turn_order_seats(d)
    DECISION_BTN_CHOICES.action_first_activator = { { first = init_pk }, { first = other_pk } }
    -- C#7, same reasoning as _show_deploy_order: phases.lua:533 raises this on
    -- the initiative holder, so the badge already carries the number.
    _show_hud_prompt(
        "FIRST ACTIVATION — you hold initiative: who activates first?",
        "I activate first",
        -- Plain ASCII: every other button LABEL in this file is (the em dash
        -- belongs to the prompt text, which is a different element).
        "Defer: P" .. other_num .. " first"
    )
end

-- ============================================================
-- End phase decision handlers
-- ============================================================

function UI_Decision._show_end_phase_claim_order(d)
    local init_pk = d.context and d.context.initiative_player or State.initiative or "player1"
    local other_pk = init_pk == "player1" and "player2" or "player1"
    local init_num = init_pk == "player1" and "1" or "2"
    local other_num = other_pk == "player1" and "1" or "2"

    -- S50 V19: the strip ("P<n> Turn") paints from State.active_player, which
    -- is still the LAST ACTIVATION's seat here -- live, it read "P2 Turn" beside
    -- "Player 1: who claims first?". Same bookkeeping as _show_relic_claim
    -- below, keyed on the seat this prompt's text names. Harmless to the flow:
    -- the claim-order answer always reaches a relic_claim raise (endgame.lua
    -- raises this prompt only when some seat has a valid claim), whose handler
    -- overwrites active_player with the claimant, and the next round's first
    -- activator is written later by _prompt_first_activator/start_action_phase.
    if init_pk ~= State.active_player then
        State.active_player = init_pk
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
    end

    -- Set dynamic button choices so btn1 → init_pk, btn2 → other_pk
    DECISION_BTN_CHOICES.end_phase_claim_order = { init_pk, other_pk }

    -- S193 (6.12): owned online (the initiative seat), so the badge names it.
    local seat_part = "Player " .. init_num .. ": "
    if UI_Decision._roll_prompt_owned(init_pk) then
        seat_part = ""
    end
    _show_hud_prompt(
        "END PHASE — " .. seat_part .. "who claims first?",
        "I claim first",
        "P" .. other_num .. " claims first"
    )
end

function UI_Decision._show_relic_claim(d)
    -- Hot-seat auto-switch handles the physical seat change; keep the
    -- State.active_player bookkeeping so downstream code (HUD, activation
    -- ordering) sees the correct current player.
    if d.player_key ~= State.active_player then
        State.active_player = d.player_key
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
    end
    UI_Decision._show_relic_claim_prompt(d)
end

---Step 1: Show claim buttons on eligible units + Pass button.
---@param d table Decision data
function UI_Decision._show_relic_claim_prompt(d)
    _relic_claim_sub_step = nil
    _relic_claim_selection = nil

    local ctx = d.context or {}
    local count = ctx.claimable and #ctx.claimable or 0

    -- S241 (equip aid): a hover area (S242) on each own unit near a husk that
    -- cannot claim (none for a bot or agent seat), and the rings.
    local why = nil
    if type(ctx.equip_aid) == "table" and Bridge and Bridge.equip_why_entries then
        why = Bridge.equip_why_entries(d.player_key, ctx.equip_aid, d.type, ctx)
    end
    if Bridge and Bridge.show_claim_buttons then
        Bridge.show_claim_buttons(d.player_key, ctx.claimable or {}, why)
    end
    if Bridge and Bridge.equip_aid_refresh then
        Bridge.equip_aid_refresh()
    end

    -- S121: no Pass button. July 2026 rulebook p16: "A unit must claim a
    -- relic if all four of these conditions are true"; FAQ p14 RELICS: "Can a
    -- unit intentionally not claim a relic even though it is able to? A: No."
    -- S241: "(n of m can claim)" counts UNITS (the aid's rows); without rows
    -- the old count of claimable (unit, husk) pairs.
    local tally = count .. " eligible"
    if type(ctx.equip_aid) == "table" then
        local n = 0
        for _, row in ipairs(ctx.equip_aid) do
            if type(row) == "table" and row.status == "ok" then
                n = n + 1
            end
        end
        tally = n .. " of " .. #ctx.equip_aid .. " can claim"
    end
    _show_hud_prompt("RELIC CLAIM — a unit must claim: click one (" .. tally .. ")", nil, nil)
end

---Step 2: After unit selected, show relic source selection.
---@param d table Decision data
function UI_Decision._show_relic_source_prompt(d)
    _relic_claim_sub_step = "source"

    if Bridge and Bridge.clear_unit_buttons then
        Bridge.clear_unit_buttons()
    end
    -- S241: the claim picker's rings go once the claimant is picked.
    if Bridge and Bridge.equip_aid_refresh then
        Bridge.equip_aid_refresh()
    end

    local ctx = d.context or {}
    local display = ctx.available_relics or State.relic_display or {}
    local has_deck = ctx.deck_has_cards

    if Bridge and Bridge.show_relic_display_buttons and #display > 0 then
        Bridge.show_relic_display_buttons(display)
    end

    local btn2_label = has_deck and "From Deck" or nil
    _show_hud_prompt(
        "Choose relic source: click a display card" .. (has_deck and " or draw from deck" or ""),
        nil,
        btn2_label
    )
end

-- ============================================================
-- Game-over overlay
-- ============================================================

local REASON_TEXT = {
    empty_deck = "Opponent's deck is empty",
    relic_dominance = "All relics controlled",
    mastery = "Mastery threshold reached",
}

---S153: the overlay's reason line. When BOTH seats ran out at the same
---Refresh, mastery decided (owner ruling 2026-11-20): say so, with the score.
---@param winner string
---@param reason string
---@return string
local function game_over_reason_text(winner, reason)
    local players = State and State.players or {}
    local p1, p2 = players.player1 or {}, players.player2 or {}
    if reason == "empty_deck" and (winner == "draw" or (p1.deck_empty_loss and p2.deck_empty_loss)) then
        local m1, m2 = tonumber(p1.mastery) or 0, tonumber(p2.mastery) or 0
        if winner == "draw" then
            return "Both decks ran out on equal mastery (" .. m1 .. "-" .. m2 .. ")"
        end
        local hi, lo = math.max(m1, m2), math.min(m1, m2)
        return "Both decks ran out: more mastery (" .. hi .. "-" .. lo .. ")"
    end
    return REASON_TEXT[reason] or reason
end

---Show the game-over overlay with winner info.
---@param winner string "player1", "player2" or "draw" (S153)
---@param reason string Win reason key
function UI_Decision.show_game_over(winner, reason)
    local pnum = winner == "player1" and "1" or "2"
    local color = winner == "player1" and "#FF6B6B" or "#6BA3FF"
    local winner_text = "Player " .. pnum .. " Wins!"
    if winner == "draw" then
        winner_text = "Draw!"
        color = "#FFFFFF"
    end
    local reason_text = game_over_reason_text(winner, reason)

    -- S48 (G11): the engine has already closed the flow (declare_winner runs
    -- State.close_flow_for_game_over before this listener fires), so nothing
    -- the prompt panel or the action panels show is live any more. Take them
    -- down with the overlay: the prompt (and its seat badge / popups), the
    -- skill / relic / legacy panels, and the bid-zone highlight -- the CA-34
    -- symptom was a lit bid zone beside the overlay. The bid-zone call is
    -- defensive (the engine no longer raises the bid after a result) and
    -- pcall'd because it touches live objects.
    UI_Decision.hide()
    UI_Decision.reset_pending_confirms()
    UI_Decision.reset_action_panels()
    if Bridge and Bridge.highlight_bid_zone then
        pcall(Bridge.highlight_bid_zone, "player1", false)
        pcall(Bridge.highlight_bid_zone, "player2", false)
    end

    UI.setAttribute("gameOverWinner", "text", winner_text)
    UI.setAttribute("gameOverWinner", "color", color)
    UI.setAttribute("gameOverReason", "text", reason_text)
    UI.setAttribute("gameOverOverlay", "active", "true")
    -- S47 F2 (found live, both games): declare_winner has already set
    -- current_phase = "game_over", but nothing refreshed the HUD strip, which
    -- kept reading "Phase: ACTION / P1 Turn" under the overlay.
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
end

-- ============================================================
-- Global XML onClick callbacks
-- ============================================================

---enginePromptBtn1 is an XmlUI element, not a 3D-object createButton --
---TTS invokes XmlUI onClick handlers as (player, value, id), where `player`
---is the clicking Player instance, NOT the (obj, player_color, alt_click)
---createButton shape used elsewhere in this codebase (e.g. setup.lua's
---onChooseDeploymentZone_N). `player` is nil when driven from
---test_harness.lua, which calls onDecisionBtn1() with no arguments.
---@param player table|nil The clicking Player instance (has a `.color` field).
function onDecisionBtn1(player)
    UI_Decision._lesson_button = "btn1" -- S244 (read once by _prompt_owner_ok)
    -- Task B4 half 2: server-side click gate. Cosmetic visibility (half 1)
    -- only hides the panel -- a client that can still see or script the
    -- button could otherwise resolve another player's decision. No-op in
    -- hot-seat play and for the two globally-owned decision types (see
    -- _prompt_owner_ok).
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    -- N3: the HUD's Start the Game is held while the connector has not taken the Hard style (no button is painted
    -- then; a stale click or a scripted one waits too). The driver's State.resolve_decision is not held.
    local pd = State.pending_decision
    local decks = rawget(_G, "DecksUI")
    if
        pd
        and pd.type == "setup_ready"
        and type(decks) == "table"
        and decks.style_holds_start
        and decks.style_holds_start()
    then
        return
    end
    -- Bid / deploy / place / placement confirmation overrides the decision-type mapping while active.
    if UI_Decision._placement_pending then
        UI_Decision.resolve_placement_confirm("confirm")
        return
    end
    -- Active terrain stage with no pending drop: btn1 is the "Skip rest" affordance.
    if
        State.placement
        and State.placement.stage
        and State.placement.stage ~= "done"
        and State.placement.stage ~= "husks"
        and State.placement._activated
    then
        local player_key = (State.placement.turn == 2) and "player2" or "player1"
        UI_Decision.on_skip_terrain_click(player_key)
        return
    end
    if UI_Decision.is_bid_confirm_active() then
        UI_Decision.resolve_bid_confirm("confirm")
        return
    end
    if UI_Decision.is_deploy_confirm_active() then
        UI_Decision.resolve_deploy_confirm("confirm")
        return
    end
    if UI_Decision.is_place_confirm_active() then
        UI_Decision.resolve_place_confirm("confirm")
        return
    end
    if UI_Decision.is_equip_confirm_active() then
        UI_Decision.resolve_equip_confirm("confirm")
        return
    end
    local d = State.pending_decision
    if not d then
        return
    end

    -- Phase 2H-49 follow-up: multi-target spell-target picker Done button.
    -- btn1 carries the running selection; resolve as soon as the player has
    -- picked at least one target. With zero picks, treat as a no-op so a
    -- stray click doesn't auto-cancel — the player can still use btn2.
    if d.type == "action_select_spell_target" and d.context and (d.context.max_targets or 1) > 1 then
        local selected = d.context.selected or {}
        if #selected > 0 then
            UI_Decision.resolve({ targets = selected })
        end
        return
    end

    -- S11: multi-target skill-target picker (Onslaught/Sweep) Done button.
    -- btn1 resolves with the running selection once at least min_targets are
    -- picked (Onslaught min 1, Sweep min 2); below the floor it's a no-op so a
    -- stray click can't submit an invalid set — the player can still use btn2.
    if d.type == "action_select_skill_target" and d.context and (d.context.max_targets or 1) > 1 then
        local selected = d.context.selected or {}
        if #selected >= (d.context.min_targets or 1) then
            UI_Decision.resolve({ targets = selected })
        end
        return
    end

    -- S11: granted-AP multi-target picker Done button (same gating as above).
    if d.type == "action_granted_ap_skill_target" and d.context and (d.context.max_targets or 1) > 1 then
        local selected = d.context.selected or {}
        if #selected >= (d.context.min_targets or 1) then
            UI_Decision.resolve({ targets = selected })
        end
        return
    end

    -- S237 round 4 (P4): an armed click-to-charge -- btn1 is its Confirm (the
    -- one confirm path, Phases.charge_confirm), never End Activation.
    if d.type == "action_choose_action" and Bridge and Bridge._charge_armed and Bridge._charge_armed.decision == d then
        if Phases and Phases.charge_confirm then
            Phases.charge_confirm()
        end
        return
    end

    -- S151: inside a granted charge / shift mode btn1 reads "Back" -- it
    -- returns to the plain granted prompt (nothing spent), never End.
    if d.type == "action_granted_ap_choose" and d.context and (d.context.charge_mode or d.context.shift_mode) then
        UI_Decision.resolve({ action = "back" })
        return
    end

    local choices = DECISION_BTN_CHOICES[d.type]
    if choices and choices[1] then
        UI_Decision.resolve(choices[1])
    end
end

---enginePromptBtn2 is an XmlUI element -- see onDecisionBtn1's doc comment
---for the (player, value, id) XmlUI onClick signature this must match.
---@param player table|nil The clicking Player instance (has a `.color` field).
function onDecisionBtn2(player)
    UI_Decision._lesson_button = "btn2" -- S244 (read once by _prompt_owner_ok)
    -- Task B4 half 2: see onDecisionBtn1's matching comment.
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    if UI_Decision._placement_pending then
        UI_Decision.resolve_placement_confirm("cancel")
        return
    end
    if UI_Decision.is_bid_confirm_active() then
        UI_Decision.resolve_bid_confirm("cancel")
        return
    end
    if UI_Decision.is_deploy_confirm_active() then
        UI_Decision.resolve_deploy_confirm("cancel")
        return
    end
    if UI_Decision.is_place_confirm_active() then
        UI_Decision.resolve_place_confirm("cancel")
        return
    end
    if UI_Decision.is_equip_confirm_active() then
        UI_Decision.resolve_equip_confirm("cancel")
        return
    end
    local d = State.pending_decision
    if not d then
        return
    end

    -- S237 round 4 (P4): an armed click-to-charge -- btn2 is its Cancel, never Undo.
    if d.type == "action_choose_action" and Bridge and Bridge._charge_armed and Bridge._charge_armed.decision == d then
        Bridge.charge_disarm()
        return
    end

    -- Special case: relic claim source sub-step — "From Deck" button
    if d.type == "relic_claim" and _relic_claim_sub_step == "source" and _relic_claim_selection then
        local sel = _relic_claim_selection
        UI_Decision.resolve({
            unit_id = sel.unit_id,
            husk_id = sel.husk_id,
            source = { type = "deck" },
        })
        return
    end

    -- Phase 2H-49: swift_reaction Pass — engine callback treats nil
    -- as "no swift played"; the DECISION_BTN_CHOICES entry is only a
    -- label placeholder.
    if d.type == "swift_reaction" then
        UI_Decision.resolve(nil)
        return
    end

    local choices = DECISION_BTN_CHOICES[d.type]
    if choices and choices[2] then
        UI_Decision.resolve(choices[2])
    end
end

---Generic skill-slot click handler. Resolves the action_choose_action
---decision with the skill registered to this slot. Called by the
---per-slot wrappers below (TTS XML onClick can't pass an argument, so
---each slot needs its own global).
---@param slot integer
---@param player table|nil The clicking Player instance (XmlUI passes
---  (player, value, id) -- see onDecisionBtn1's doc comment). nil when
---  driven from test_harness.lua / a bare wrapper call.
local function _on_skill_slot_click(slot, player)
    -- Audit Item 6: gate on the prompt owner, same predicate as
    -- onDecisionBtn1/2 -- otherwise an opponent's client can click a slot
    -- to resolve the active player's skill choice for them.
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    local d = State.pending_decision
    -- Phase 2H-53: the skills panel is also live during a granted-AP
    -- sub-activation (Adrenaline / Unstoppable Rush), where a slot click
    -- resolves the same { action="skill", skill_name } shape.
    if not d or (d.type ~= "action_choose_action" and d.type ~= "action_granted_ap_choose") then
        return
    end
    local skill_name = UI_Decision._skill_slot(slot)
    if not skill_name then
        return
    end
    UI_Decision.resolve({ action = "skill", skill_name = skill_name })
end

function onSkillBtn1Click(player)
    _on_skill_slot_click(1, player)
end
function onSkillBtn2Click(player)
    _on_skill_slot_click(2, player)
end
function onSkillBtn3Click(player)
    _on_skill_slot_click(3, player)
end
function onSkillBtn4Click(player)
    _on_skill_slot_click(4, player)
end
function onSkillBtn5Click(player)
    _on_skill_slot_click(5, player)
end
function onSkillBtn6Click(player)
    _on_skill_slot_click(6, player)
end

---Toggle the unit-skills panel between collapsed (only the toggle
---visible) and expanded (toggle + skill buttons). Clicking a skill
---button collapses the panel implicitly via the next prompt's default
---hide; this toggle is for opening/closing without selecting a skill.
function onSkillsToggle(player)
    -- S193 (O6): the panel is the prompt owner's; another seat's click on its
    -- toggle would fold it under them. A scripted call (no Player) passes.
    if player and not _prompt_owner_ok(player.color) then
        return
    end
    UI_Decision._toggle_skill_panel()
end

-- ============================================================
-- Active-relic onClick handlers (Phase 2H-36)
-- ============================================================

---Dispatch a click on the engineRelicBtnN button. Reads the slot's
---button metadata (set by _show_active_relic_panel) and, since S93 (ruling
---M6-ctl-1), RESOLVES the action menu with `{ action = "relic",
---relic_button }`; Phases._action_relic re-reads the live
---ActiveRelics.get_available list and opens the relic's prompt
---(action_use_fang, action_use_spelleater or everkeep_reliquary). The active
---decision must still be action_choose_action.
---@param slot integer
---@param player table|nil The clicking Player instance -- see
---  _on_skill_slot_click's doc comment.
local function _on_relic_slot_click(slot, player)
    -- Audit Item 6: gate on the prompt owner (see _on_skill_slot_click).
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    local d = State.pending_decision
    if not d or d.type ~= "action_choose_action" then
        return
    end
    local entry = UI_Decision._relic_slot(slot)
    if not entry then
        return
    end
    local act = State.current_activation
    if not act then
        return
    end
    -- S93 (M6 stage 2, ruling M6-ctl-1): ONE door. The click resolves the menu
    -- with the relic verb, and Phases._action_execute (Phases._action_relic)
    -- re-reads the live ActiveRelics list and dispatches exactly as this
    -- handler used to (_prompt_relic_attack_target / _prompt_relic_spell_pick
    -- / _prompt_relic_swap). The bot answers the menu with the same verb.
    -- UI_Decision.resolve hides the HUD and clears the Target buttons, and
    -- State.resolve_decision clears `_queued` (Audit Item 7) before the
    -- callback runs.
    UI_Decision.resolve({ action = "relic", relic_button = entry.button_id })
end

function onRelicBtn1Click(player)
    _on_relic_slot_click(1, player)
end
function onRelicBtn2Click(player)
    _on_relic_slot_click(2, player)
end
function onRelicBtn3Click(player)
    _on_relic_slot_click(3, player)
end
function onRelicBtn4Click(player)
    _on_relic_slot_click(4, player)
end

---Toggle the active-relic panel collapsed/expanded.
function onRelicsToggle(player)
    -- S193 (O6): the panel is the prompt owner's; another seat's click on its
    -- toggle would fold it under them. A scripted call (no Player) passes.
    if player and not _prompt_owner_ok(player.color) then
        return
    end
    UI_Decision._toggle_relic_panel()
end

-- ============================================================
-- Legacy-ability onClick handlers (S28 Stage E)
-- ============================================================

---Dispatch a click on the engineLegacyBtnN button. Reads the slot's button
---metadata (set by _show_legacy_panel) and, since S93 (ruling M6-ctl-1),
---RESOLVES the action menu with `{ action = "legacy", legacy_name }` --
---Phases._action_execute -> Phases._action_legacy re-reads the live
---Legacies.get_available_actions list and opens the matching prompt. The same
---shape as _on_relic_slot_click: the click is gated on the PROMPT OWNER (Audit
---Item 6), and the menu leaves the slot through State.resolve_decision, which
---clears `_queued` before the callback runs (Audit Item 7: a stale
---`_queued = true` would let a later displacement "rescue" a decision that
---already left the system).
---@param slot integer
---@param player table|nil The clicking Player instance -- see
---  _on_skill_slot_click's doc comment.
local function _on_legacy_slot_click(slot, player)
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    local d = State.pending_decision
    if not d or d.type ~= "action_choose_action" then
        return
    end
    local entry = UI_Decision._legacy_slot(slot)
    if not entry then
        return
    end
    local act = State.current_activation
    if not act then
        return
    end
    -- S93 (M6 stage 2, ruling M6-ctl-1): ONE door, as _on_relic_slot_click.
    UI_Decision.resolve({ action = "legacy", legacy_name = entry.legacy_name })
end

function onLegacyBtn1Click(player)
    _on_legacy_slot_click(1, player)
end
function onLegacyBtn2Click(player)
    _on_legacy_slot_click(2, player)
end
function onLegacyBtn3Click(player)
    _on_legacy_slot_click(3, player)
end
function onLegacyBtn4Click(player)
    _on_legacy_slot_click(4, player)
end

---Toggle the legacy-ability panel collapsed/expanded.
function onLegaciesToggle(player)
    -- S193 (O6): the panel is the prompt owner's; another seat's click on its
    -- toggle would fold it under them. A scripted call (no Player) passes.
    if player and not _prompt_owner_ok(player.color) then
        return
    end
    UI_Decision._toggle_legacy_panel()
end

---Dispatch a click on the engineSpellPickBtnN button. Resolves the
---action_use_spelleater decision with the chosen spell_name.
---@param slot integer
---@param player table|nil The clicking Player instance -- see
---  _on_skill_slot_click's doc comment.
local function _on_spell_pick_slot_click(slot, player)
    -- Audit Item 6: gate on the prompt owner -- this popup lists the
    -- caster's own hand spells, so an opponent's client must not resolve
    -- it either.
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    local d = State.pending_decision
    if not d or d.type ~= "action_use_spelleater" then
        return
    end
    local spell_name = UI_Decision._spell_pick_slot(slot)
    if not spell_name then
        return
    end
    UI_Decision.resolve({ spell_name = spell_name })
end

function onSpellPickBtn1Click(player)
    _on_spell_pick_slot_click(1, player)
end
function onSpellPickBtn2Click(player)
    _on_spell_pick_slot_click(2, player)
end
function onSpellPickBtn3Click(player)
    _on_spell_pick_slot_click(3, player)
end
function onSpellPickBtn4Click(player)
    _on_spell_pick_slot_click(4, player)
end
function onSpellPickBtn5Click(player)
    _on_spell_pick_slot_click(5, player)
end
function onSpellPickBtn6Click(player)
    _on_spell_pick_slot_click(6, player)
end

---Dispatch a click on the engineSwiftReactionBtnN button. Resolves the
---pending decision with {card_name = slot_name} for any decision type
---registered in CARD_PICK_TYPES (Task B3 piece 1) — not just
---"swift_reaction". Naming the card is ALL the click does: on the
---swift_reaction path, door 9's answer callback (S32) then walks the
---def's own target shape (target_slots / target_filter), so a
---target-needing swift — Rush of Salvation's unit+position walk (S34)
---among them — collects its answers AFTER this resolve; counter-spell /
---reversion still auto-derive theirs from the trigger context. There is
---no "swift_target_pick" decision type — the old promise of one here
---predates the answer protocol. Swifts whose emitters remain bare or
---whose windows lack a picker are tracked in spells_swift.lua's
---seat-dead roster, not here.
---
---Review fix (major): prefers _card_pick_values (the resolved value a
---_show_card_pick_panel caller supplied via entry.name/entry.label) over
---the displayed _swift_reaction_slot label, so a decorative .label can
---never leak into the resolved card_name. _card_pick_values is empty for
---the plain swift_reaction path (reset on every _show_swift_reaction_panel
---render), so that path falls through to _swift_reaction_slot unchanged.
---
---Fix round 1 (2026-08-04 Phase C Task 5 review, finding 2): a click whose
---resolved value is the _CARD_PICK_MORE sentinel (only possible when
---_show_card_pick_panel paginated -- see _render_card_pick_page) advances
---the page and RE-RENDERS instead of resolving the decision. Checked after
---the existing CARD_PICK_TYPES gate above, so a "More" click against a
---decision type that was never registered for card-pick clicks is still a
---no-op, exactly like a real-card click would be.
---@param slot integer
---@param player table|nil The clicking Player instance -- see
---  _on_skill_slot_click's doc comment.
local function _on_swift_reaction_slot_click(slot, player)
    -- Audit Item 6: gate on the prompt owner -- this popup lists the
    -- responder's own hand, the exact hidden-information leak this feature
    -- exists to close.
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    local d = State.pending_decision
    if not d or not CARD_PICK_TYPES[d.type] then
        return
    end
    local value = _card_pick_values[slot]
    if value == _CARD_PICK_MORE then
        if _card_pick_state then
            _card_pick_state.page = _card_pick_state.page + 1
            _render_card_pick_page()
        end
        return
    end
    local card_name = value or UI_Decision._swift_reaction_slot(slot)
    if not card_name then
        return
    end
    UI_Decision.resolve({ card_name = card_name })
end

function onSwiftReactionBtn1Click(player)
    _on_swift_reaction_slot_click(1, player)
end
function onSwiftReactionBtn2Click(player)
    _on_swift_reaction_slot_click(2, player)
end
function onSwiftReactionBtn3Click(player)
    _on_swift_reaction_slot_click(3, player)
end
function onSwiftReactionBtn4Click(player)
    _on_swift_reaction_slot_click(4, player)
end
function onSwiftReactionBtn5Click(player)
    _on_swift_reaction_slot_click(5, player)
end
function onSwiftReactionBtn6Click(player)
    _on_swift_reaction_slot_click(6, player)
end

---Dispatch a click on engineKnockbackBtnN. Resolves either the
---knockback_decision or the pull_decision pending_decision with the
---integer distance N. Btn0 is Decline (0 = no push/pull). Engine
---handlers (Knockback's _register_knockback_generic continuation,
---Pull's _do_pull_prompt) call Movement.force_push / force_pull only
---when distance > 0. The panel is shared between both skills since
---the rules text is identical ("up to N inches").
---@param distance integer 0 (decline) or 1..5 inches
---@param player table|nil The clicking Player instance -- see
---  _on_skill_slot_click's doc comment.
local function _on_knockback_slot_click(distance, player)
    -- Audit Item 6: gate on the prompt owner -- not a hidden-information
    -- leak (the distance choice is public), but an opponent's client must
    -- not be able to resolve someone else's decision.
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    local d = State.pending_decision
    if not d or (d.type ~= "knockback_decision" and d.type ~= "pull_decision") then
        return
    end
    UI_Decision.resolve(distance)
end

function onKnockbackBtn0Click(player)
    _on_knockback_slot_click(0, player)
end
function onKnockbackBtn1Click(player)
    _on_knockback_slot_click(1, player)
end
function onKnockbackBtn2Click(player)
    _on_knockback_slot_click(2, player)
end
function onKnockbackBtn3Click(player)
    _on_knockback_slot_click(3, player)
end
function onKnockbackBtn4Click(player)
    _on_knockback_slot_click(4, player)
end
function onKnockbackBtn5Click(player)
    _on_knockback_slot_click(5, player)
end

---Dispatch a click on the engineDiscardPickBtnN button. Resolves either:
---* action_select_skill_discard_spell with {choice=spell_name, from_player=...}
---  (Spell Recall — enumerates both players' discards)
---* action_select_skill_reforge_item with {choice=item_name, from_player=caster_owner}
---  (Reforge — caster's own discard only, Phase 2H-46)
---* action_select_skill_necromancy with {choice=card_name, from_player=caster_owner}
---  (Necromancy — caster's own discard only, S24 Stage 7)
---The slot panel is shared between all three flows; dispatch routes on the
---pending decision type.
---@param slot integer
---@param player table|nil The clicking Player instance -- see
---  _on_skill_slot_click's doc comment.
local function _on_discard_pick_slot_click(slot, player)
    -- Audit Item 6: gate on the prompt owner -- this popup can list the
    -- viewer's own discard.
    local clicking_color = player and player.color or nil
    if not _prompt_owner_ok(clicking_color) then
        return
    end
    local d = State.pending_decision
    if not d then
        return
    end
    if
        d.type ~= "action_select_skill_discard_spell"
        and d.type ~= "action_select_skill_reforge_item"
        and d.type ~= "action_select_skill_necromancy"
    then
        return
    end
    local entry = UI_Decision._discard_pick_slot(slot)
    if not entry then
        return
    end
    UI_Decision.resolve({ choice = entry.name, from_player = entry.from_player })
end

function onDiscardPickBtn1Click(player)
    _on_discard_pick_slot_click(1, player)
end
function onDiscardPickBtn2Click(player)
    _on_discard_pick_slot_click(2, player)
end
function onDiscardPickBtn3Click(player)
    _on_discard_pick_slot_click(3, player)
end
function onDiscardPickBtn4Click(player)
    _on_discard_pick_slot_click(4, player)
end
function onDiscardPickBtn5Click(player)
    _on_discard_pick_slot_click(5, player)
end
function onDiscardPickBtn6Click(player)
    _on_discard_pick_slot_click(6, player)
end

-- ============================================================
-- Placement confirm/cancel prompt + skip-terrain HUD button
-- ============================================================

---Show a confirm/cancel prompt for a pending placement drop. Painted on the
---existing `enginePrompt` HUD panel; clicks on btn1/btn2 are routed through
---`onDecisionBtn1` / `onDecisionBtn2` which check `_placement_pending` first.
---When the drop is a husk overlapping untagged terrain, swap seat to the
---opponent and reword the prompt — only the opponent can judge whether the
---drop is on a low (allowed) or tall (illegal) part of the texture.
---@param payload table {guid, kind = "terrain"|"husk", ...}
function UI_Decision.show_placement_confirm(payload)
    UI_Decision._placement_pending = payload
    if not payload then
        return
    end
    if payload.kind == "husk" and payload.requires_arbitration then
        local placing = payload.placing_player or "player1"
        local opponent = (placing == "player1") and "player2" or "player1"
        if Bridge and Bridge.switch_seat_for_player then
            pcall(function()
                Bridge.switch_seat_for_player(opponent)
            end)
        end
        -- Task B4: bypasses UI_Decision.show(), so the owner must be set
        -- here. The OPPONENT judges the drop, not the placer.
        _current_prompt_owner = opponent
        _show_hud_prompt("Your opponent is placing a husk on terrain piece. Allow/reject placement.", "Allow", "Reject")
        return
    end
    -- Task B4: bypasses UI_Decision.show(), so the owner must be set here.
    _current_prompt_owner = payload.placing_player
    local kind_label = payload.kind == "terrain" and "this terrain piece" or "this husk"
    _show_hud_prompt("Lock " .. kind_label .. " in place?", "Confirm", "Cancel")
end

---HUD callback: skip remaining terrain placements for `player`.
---@param player "player1"|"player2"
function UI_Decision.on_skip_terrain_click(player)
    if Placement and Placement.request_skip then
        Placement.request_skip(player)
    end
end

---Resolve the confirm/cancel placement prompt.
---@param choice string "confirm" or "cancel"
function UI_Decision.resolve_placement_confirm(choice)
    -- Capture arbitration state before clearing — we may need to swap the
    -- seat back to the placing player on a reject (confirm_pending advances
    -- the turn and re-points the seat naturally).
    local pending = UI_Decision._placement_pending
    local was_arbitration = pending and pending.requires_arbitration
    local placing_player = pending and pending.placing_player
    UI_Decision._placement_pending = nil
    if choice == "confirm" then
        if Placement and Placement.confirm_pending then
            Placement.confirm_pending()
        end
    else
        if Placement and Placement.cancel_pending then
            Placement.cancel_pending()
        end
        -- Cancel during arbitration: seat is currently on the opponent (we
        -- swapped to them to take the decision); flip back to the placer so
        -- they can re-drop the husk.
        if was_arbitration and placing_player and Bridge and Bridge.switch_seat_for_player then
            pcall(function()
                Bridge.switch_seat_for_player(placing_player)
            end)
        end
    end
    -- Re-show the stage banner if placement is still active. When placement
    -- finished (stage=done), confirm_pending may have already advanced to
    -- the deploy phase and queued a new prompt (deploy_select activates
    -- enginePrompt with its own label) — don't blindly hide here, that
    -- clobbered the deploy prompt and froze the game. Only hide when
    -- there's no pending decision driving the panel.
    if State.placement and State.placement.stage and State.placement.stage ~= "done" then
        UI_Decision._show_placement_stage_banner()
    elseif not State.pending_decision then
        UI.setAttribute("enginePrompt", "active", "false")
        -- One of the three paths that hide enginePrompt WITHOUT going through
        -- UI_Decision.hide(). Nothing is visible either way (the badge is a
        -- child of this panel), but UI_Decision.get_seat_badge() -- the
        -- accessor the in-TTS harness reads, because setAttribute is async --
        -- would otherwise keep reporting the label of the prompt that just
        -- went away. See UI_Decision.clear_seat_badge.
        UI_Decision.clear_seat_badge()
    end
end

---Paint a "Player N: place a terrain piece (K of N)" stage banner on the
---enginePrompt panel. Called whenever placement enters a new stage / turn.
---Task B4: this is the sixth of seven _show_hud_prompt call sites that
---bypass UI_Decision.show() (the five confirm dialogs, this banner, and
---_show_relic_source_prompt), and unlike the five confirm dialogs it
---repaints repeatedly as placement alternates turns -- so it must set (and
---clear) _current_prompt_owner itself on EVERY call, or a stale owner from
---a prior turn's confirm dialog leaks into this turn's banner and freezes
---the player whose turn it actually is out of their own "Skip rest" button.
function UI_Decision._show_placement_stage_banner()
    if not State.placement or not State.placement.stage then
        return
    end
    local stage = State.placement.stage
    if stage == "done" then
        UI.setAttribute("enginePrompt", "active", "false")
        _current_prompt_owner = nil
        -- Second of the three direct hides; see UI_Decision.clear_seat_badge.
        UI_Decision.clear_seat_badge()
        return
    end
    local turn = State.placement.turn or 1
    _current_prompt_owner = (turn == 2) and "player2" or "player1"
    -- C#7. This line used to open with a full "Player 2 (Blue)" seat label,
    -- derived from State.players[pk].color so it could not disagree with the
    -- badge -- which was the right fix for the previous bug (a hardcoded
    -- "Player 1 (Red)" pair) and the wrong shape. The badge is painted from
    -- the SAME _current_prompt_owner set two lines up and sits immediately to
    -- the left, so the panel read "P1 Red | Player 1 (Red): place a terrain
    -- piece". The 2026-08-13 screenshot pass filed exactly that double-naming
    -- as its first defect. Two elements cannot contradict each other if only
    -- one of them names the seat.
    --
    -- What is left is the instruction, which is what changes between stages;
    -- who it is aimed at is the badge's job and the badge is repainted on the
    -- same call. (placement.lua:1334 and :1979-1980 still spell the seat out
    -- in their CHAT lines -- correctly, chat has no badge.)
    local label
    if stage == "husks" then
        label = "Place a husk on the battlefield"
        _show_hud_prompt(label, nil, nil)
    else
        -- Stage K corresponds to each player's K-th piece (both players place
        -- in the same stage before advancing). Total = the smaller of bag
        -- count and the rules cap (Placement.PIECES_PER_PLAYER).
        local k = (Placement and Placement._stage_index and Placement._stage_index()) or 1
        local total = (Placement and Placement._terrain_count) or 4
        label = "Place a terrain piece (" .. k .. " of " .. total .. ")"
        -- S239: the other seat's skip is a proposal this seat answers (rules
        -- §3.2: terrain ends early only by agreement).
        local sk = State.placement.skip_request or {}
        local other_key = (turn == 2) and "p1" or "p2"
        if sk[other_key] then
            local may = not (Placement and Placement.seat_may_place) or Placement.seat_may_place(_current_prompt_owner)
            if may then
                label = "Your opponent asks to end terrain placement: click Skip rest to agree, or place a piece"
            else
                label =
                    "Your opponent asks to end terrain placement and you have placed all your pieces: click Skip rest"
            end
        end
        _show_hud_prompt(label, "Skip rest", nil)
    end
    -- S193 (2.3): the turn strip follows the placing seat
    -- (UI_Engine.turn_strip_seat), so repaint it with the banner.
    if UI_Engine and UI_Engine.update then
        pcall(UI_Engine.update)
    end
end

-- Update the stage banner whenever placement progresses.
Events.on("on_placement_started", function()
    UI_Decision._show_placement_stage_banner()
end, { source_id = "ui:placement_started" })

Events.on("on_placement_stage_change", function()
    UI_Decision._show_placement_stage_banner()
end, { source_id = "ui:placement_stage_change" })

-- Priority 2 (prevention tier) so this banner-hide fires BEFORE the default
-- priority-3 placement:activate_callback that advances to the deploy phase
-- and queues its own deploy_select prompt. Without the explicit priority the
-- two handlers race and the deploy prompt sometimes ends up hidden.
---The registered on_placement_complete listener, as a named function so a spec
---can invoke the exact closure that ships (ui_spec's Events.reset() drops
---module-load subscriptions, so firing the event proves nothing).
function UI_Decision._on_placement_complete()
    UI.setAttribute("enginePrompt", "active", "false")
    -- Third of the three direct hides; see UI_Decision.clear_seat_badge.
    UI_Decision.clear_seat_badge()
end

Events.on("on_placement_complete", UI_Decision._on_placement_complete, {
    source_id = "ui:placement_complete",
    priority = 2,
})

-- Bridge on_pending_drop into the prompt. Module-load subscription; tests
-- using Events.reset() can call show_placement_confirm directly.
Events.on("on_pending_drop", function(payload)
    UI_Decision.show_placement_confirm(payload)
end, { source_id = "ui:placement_pending" })

-- ============================================================
-- XML onClick callbacks (TTS globals) — Engine HUD
-- ============================================================

---Dismiss the game-over overlay.
function onGameOverDismiss()
    UI.setAttribute("gameOverOverlay", "active", "false")
end

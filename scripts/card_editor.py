"""
Streamlit UI for filling in missing card data.

Per card type requirements:
  Seeker/Unit:   Echo Cost, Skills (with taxonomy), Full Text (optional)
  Legacy:        Full Text (no echo cost)
  Channel/Swift: Echo Cost, Full Text, Skills (optional)
  Attachment:    Echo Cost, Skills, Full Text
  Relic:         Skills, Full Text (no echo cost - claimed from husks)
  Terrain:       Skills, Full Text (optional), no echo cost

Skill taxonomy is stored separately in skill_taxonomy.json.
When a skill's description/AP cost is entered, it's saved to the taxonomy
and auto-filled for all future cards with that skill.

Usage:
    streamlit run scripts/card_editor.py
"""

import contextlib
import json
import os

import streamlit as st

BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB_PATH = os.path.join(BASE_DIR, "data", "card_database.json")
TAXONOMY_PATH = os.path.join(BASE_DIR, "data", "skill_taxonomy.json")

# Which fields are needed/optional per card type
CARD_TYPE_FIELDS = {
    "seeker": {"echo_cost": True, "skills": True, "full_text": "optional"},
    "unit": {"echo_cost": True, "skills": True, "full_text": "optional"},
    "legacy": {"echo_cost": "starting_echo", "skills": True, "full_text": "optional"},
    "channel": {"echo_cost": True, "skills": "optional", "full_text": True},
    "swift": {"echo_cost": True, "skills": "optional", "full_text": True},
    "attachment": {"echo_cost": True, "skills": True, "full_text": "optional"},
    "relic": {"echo_cost": False, "skills": "optional", "full_text": "optional"},
    "terrain": {"echo_cost": False, "skills": True, "full_text": "optional"},
}


def load_db():
    with open(DB_PATH, encoding="utf-8") as f:
        return json.load(f)


def save_db(db):
    with open(DB_PATH, "w", encoding="utf-8") as f:
        json.dump(db, f, indent=2, ensure_ascii=False)


def load_taxonomy():
    if os.path.exists(TAXONOMY_PATH):
        with open(TAXONOMY_PATH, encoding="utf-8") as f:
            return json.load(f)
    return {}


def save_taxonomy(tax):
    with open(TAXONOMY_PATH, "w", encoding="utf-8") as f:
        json.dump(tax, f, indent=2, ensure_ascii=False)


def card_completeness(card, fields):
    """Return (filled, total) count for required fields."""
    total = 0
    filled = 0
    ct = card["card_type"]
    f = fields.get(ct, {})

    if f.get("echo_cost"):
        total += 1
        if card.get("echo_cost") is not None:
            filled += 1
    if f.get("full_text") is True:
        total += 1
        if card.get("ability_text"):
            filled += 1
    if f.get("skills") is True:
        total += 1
        skills = card.get("skills", [])
        if skills:
            tax = st.session_state.get("taxonomy", {})
            all_defined = all(tax.get(s["name"], {}).get("levels", {}).get(str(s.get("level", 1)), "") for s in skills)
            if all_defined:
                filled += 1
    return filled, total


def page_card_editor():
    """Card review and editing page."""
    st.title("Malediction Card Editor")

    db = st.session_state.db
    cards = db["cards"]
    taxonomy = st.session_state.taxonomy

    # ── Sidebar filters ──
    st.sidebar.header("Filters")

    type_options = sorted(set(c["card_type"] for c in cards))
    selected_types = st.sidebar.multiselect("Card type", type_options, default=type_options)

    show_mode = st.sidebar.radio(
        "Show",
        ["All", "Incomplete required fields", "Missing echo cost", "Missing full text", "Missing skill definitions"],
    )

    faction_options = sorted(set(c.get("faction", "Neutral") for c in cards))
    selected_factions = st.sidebar.multiselect("Faction", faction_options, default=faction_options)

    # Filter
    filtered = []
    for c in cards:
        if c["card_type"] not in selected_types:
            continue
        if c.get("faction", "Neutral") not in selected_factions:
            continue

        ct = c["card_type"]
        f = CARD_TYPE_FIELDS.get(ct, {})

        if show_mode == "Missing echo cost":
            if not f.get("echo_cost") or c.get("echo_cost") is not None:
                continue
        elif show_mode == "Missing full text":
            if not f.get("full_text") or c.get("ability_text"):
                continue
        elif show_mode == "Missing skill definitions":
            skills = c.get("skills", [])
            if not skills:
                continue
            all_defined = all(
                taxonomy.get(s["name"], {}).get("levels", {}).get(str(s.get("level", 1)), "") for s in skills
            )
            if all_defined:
                continue
        elif show_mode == "Incomplete required fields":
            filled, total = card_completeness(c, CARD_TYPE_FIELDS)
            if total == 0 or filled == total:
                continue

        filtered.append(c)

    # Progress
    st.sidebar.markdown("---")
    st.sidebar.subheader("Progress")

    cost_need = [c for c in cards if CARD_TYPE_FIELDS.get(c["card_type"], {}).get("echo_cost")]
    cost_done = sum(1 for c in cost_need if c.get("echo_cost") is not None)
    st.sidebar.metric("Echo cost / starting echo", f"{cost_done}/{len(cost_need)}")

    text_need = [c for c in cards if CARD_TYPE_FIELDS.get(c["card_type"], {}).get("full_text") is True]
    text_done = sum(1 for c in text_need if c.get("ability_text"))
    st.sidebar.metric("Full text (required)", f"{text_done}/{len(text_need)}")

    # Count unique (skill, level) pairs in use across all cards
    skill_level_pairs = set()
    for c in cards:
        for s in c.get("skills", []):
            skill_level_pairs.add((s["name"], s.get("level", 1)))
    pairs_defined = sum(
        1 for name, level in skill_level_pairs if taxonomy.get(name, {}).get("levels", {}).get(str(level), "")
    )
    st.sidebar.metric("Skill-level definitions", f"{pairs_defined}/{len(skill_level_pairs)}")

    st.sidebar.markdown("---")
    st.sidebar.caption("Fields per card type:")
    st.sidebar.markdown(
        "**Seeker/Unit**: cost, skills, text?\n\n"
        "**Legacy**: starting echo, skills, text\n\n"
        "**Channel/Swift**: cost, text, skills?\n\n"
        "**Attachment**: cost, skills, text\n\n"
        "**Relic**: skills, text\n\n"
        "**Terrain**: skills, text?"
    )

    # ── Main area ──
    st.caption(f"Showing {len(filtered)} of {len(cards)} cards")

    if not filtered:
        st.success("All cards matching the filter are complete!")
        return

    # Card selector
    card_names = [f"{c['name']} ({c['card_type']})" for c in filtered]
    if "card_idx" not in st.session_state:
        st.session_state.card_idx = 0

    selected_idx = st.selectbox(
        "Select card",
        range(len(filtered)),
        index=min(st.session_state.card_idx, len(filtered) - 1),
        format_func=lambda i: card_names[i],
    )
    st.session_state.card_idx = selected_idx

    card = filtered[selected_idx]
    ct = card["card_type"]
    fields = CARD_TYPE_FIELDS.get(ct, {})
    db_idx = next(i for i, c in enumerate(cards) if c["slug"] == card["slug"])

    # Navigation
    nav_cols = st.columns([1, 1, 8])
    with nav_cols[0]:
        if st.button("← Prev") and selected_idx > 0:
            st.session_state.card_idx = selected_idx - 1
            st.rerun()
    with nav_cols[1]:
        if st.button("Next →") and selected_idx < len(filtered) - 1:
            st.session_state.card_idx = selected_idx + 1
            st.rerun()

    st.markdown("---")

    # ── Card display ──
    col_img, col_data = st.columns([1, 1])

    with col_img:
        if card.get("image_url"):
            st.image(card["image_url"], use_container_width=True)
        else:
            st.warning("No image URL")

    with col_data:
        st.subheader(card["name"])

        # Info summary
        info = [f"**Type:** {ct}"]
        if card.get("rank"):
            info.append(f"**Rank:** {card['rank']}")
        if card.get("faction"):
            info.append(f"**Faction:** {card['faction']}")
        if card.get("subtypes"):
            info.append(f"**Subtypes:** {', '.join(card['subtypes'])}")
        if card.get("stats"):
            s = card["stats"]
            info.append(
                f"**Stats:** ACC {s.get('accuracy', '–')} | "
                f"POW {s.get('power_hit', '–')}/{s.get('power_graze', '–')} | "
                f"RNG {s.get('range', '–')} | SPD {s.get('speed', '–')} | "
                f"DEF {s.get('defense', '–')} | HP {s.get('health', '–')}"
            )
        st.markdown("  \n".join(info))

        # ── Echo Cost / Starting Echo ──
        if fields.get("echo_cost"):
            is_starting_echo = fields["echo_cost"] == "starting_echo"
            st.markdown("---")
            if is_starting_echo:
                st.markdown("**Starting Echo** *(required — passive echo this legacy grants)*")
            else:
                st.markdown("**Echo Cost** *(required)*")
            cur_cost = card.get("echo_cost")
            cost_cols = st.columns([2, 1])
            with cost_cols[0]:
                cost_val = st.number_input(
                    "Starting echo" if is_starting_echo else "Echo cost value",
                    min_value=0,
                    max_value=99,
                    value=cur_cost if cur_cost is not None else 0,
                    step=1,
                    key=f"cost_{card['slug']}",
                    label_visibility="collapsed",
                )
            with cost_cols[1]:
                cost_set = st.checkbox(
                    "Confirmed",
                    value=cur_cost is not None,
                    key=f"cost_set_{card['slug']}",
                )
        else:
            cost_val = None
            cost_set = False

        # ── Skills ──
        show_skills = fields.get("skills")
        if show_skills:
            st.markdown("---")
            label = "**Skills**" + (" *(optional)*" if show_skills == "optional" else " *(required)*")
            st.markdown(label)

            current_skills = card.get("skills", [])

            edited_skills = []
            skills_to_save_to_taxonomy = {}

            for si, skill in enumerate(current_skills):
                sname = skill["name"]
                slevel = skill.get("level", 1)
                tax_entry = taxonomy.get(sname, {})
                tax_levels = tax_entry.get("levels", {})
                level_desc = tax_levels.get(str(slevel), "")

                with st.expander(f"{sname} (Level {slevel})", expanded=not level_desc):
                    sk_cols = st.columns([3, 1, 1])
                    with sk_cols[0]:
                        new_name = st.text_input(
                            "Skill name",
                            value=sname,
                            key=f"sname_{card['slug']}_{si}",
                        )
                    with sk_cols[1]:
                        new_level = st.number_input(
                            "Level",
                            min_value=1,
                            max_value=20,
                            value=slevel,
                            key=f"slevel_{card['slug']}_{si}",
                        )
                    with sk_cols[2]:
                        new_ap = st.number_input(
                            "AP cost",
                            min_value=0,
                            max_value=10,
                            value=tax_entry.get("ap_cost") if tax_entry.get("ap_cost") is not None else 0,
                            key=f"sap_{card['slug']}_{si}",
                            help="0 = passive / no AP cost",
                        )

                    # Re-lookup level desc in case user changed level
                    lookup_tax = taxonomy.get(new_name, {})
                    lookup_levels = lookup_tax.get("levels", {})
                    exact_desc = lookup_levels.get(str(new_level), "")
                    # Fallback to level 1 description if this level isn't defined yet
                    fallback_desc = lookup_levels.get("1", "") if not exact_desc else ""
                    autofill_desc = exact_desc or fallback_desc

                    new_desc = st.text_area(
                        f"Description for level {new_level}",
                        value=autofill_desc,
                        height=80,
                        key=f"sdesc_{card['slug']}_{si}",
                        help="Description for this skill at this level. Saved to skill taxonomy.",
                    )
                    if exact_desc:
                        st.caption(f"✓ From taxonomy (level {new_level})")
                    elif fallback_desc:
                        st.caption(f"⚠ Pre-filled from level 1 — edit for level {new_level}")
                    else:
                        st.caption(f"⚠ Level {new_level} not yet defined in taxonomy")

                    # Show other defined levels for reference
                    other_levels = {k: v for k, v in lookup_levels.items() if k != str(new_level) and v}
                    if other_levels:
                        with st.popover("Other levels defined"):
                            for lv, desc in sorted(other_levels.items()):
                                st.markdown(f"**Level {lv}:** {desc}")

                    remove = st.checkbox("Remove this skill", key=f"sremove_{card['slug']}_{si}")

                    if not remove:
                        edited_skills.append({"name": new_name, "level": new_level})
                        if new_desc.strip() or new_ap:
                            skills_to_save_to_taxonomy[new_name] = {
                                "ap_cost": new_ap,
                                "level_key": str(new_level),
                                "level_desc": new_desc.strip(),
                            }

            # Add new skill
            st.markdown("")
            st.markdown("**Add skill**")
            all_tax_names = sorted(taxonomy.keys())
            add_cols = st.columns([3, 1, 1])
            with add_cols[0]:
                new_skill_input = st.text_input(
                    "Skill name",
                    key=f"add_skill_{card['slug']}",
                    help="Type a new skill name or an existing one from taxonomy",
                )
            with add_cols[1]:
                add_level = st.number_input(
                    "Level",
                    min_value=1,
                    max_value=20,
                    value=1,
                    key=f"add_level_{card['slug']}",
                )
            with add_cols[2]:
                # Autofill AP from taxonomy if skill exists
                add_tax = taxonomy.get(new_skill_input, {}) if new_skill_input else {}
                add_ap = st.number_input(
                    "AP cost",
                    min_value=0,
                    max_value=10,
                    value=add_tax.get("ap_cost") if add_tax.get("ap_cost") is not None else 0,
                    key=f"add_ap_{card['slug']}",
                    help="0 = passive / no AP cost",
                )

            if new_skill_input:
                # Suggest existing taxonomy skills
                matches = [n for n in all_tax_names if new_skill_input.lower() in n.lower()]
                if matches and matches != [new_skill_input]:
                    st.caption(f"Taxonomy matches: {', '.join(matches[:8])}")

                # Autofill description from taxonomy — exact level, then fallback to level 1
                add_tax_levels = add_tax.get("levels", {})
                add_exact_desc = add_tax_levels.get(str(add_level), "")
                add_fallback_desc = add_tax_levels.get("1", "") if not add_exact_desc else ""
                add_prefill = add_exact_desc or add_fallback_desc
                add_desc = st.text_area(
                    f"Description for level {add_level}",
                    value=add_prefill,
                    height=80,
                    key=f"add_desc_{card['slug']}",
                    help="Description for this skill at this level. Saved to skill taxonomy.",
                )
                if add_exact_desc:
                    st.caption(f"✓ From taxonomy (level {add_level})")
                elif add_fallback_desc:
                    st.caption(f"⚠ Pre-filled from level 1 — edit for level {add_level}")
            else:
                add_desc = ""

        # ── Full Text ──
        show_text = fields.get("full_text")
        if show_text:
            st.markdown("---")
            label = "**Full Text / Ability Description**"
            label += " *(optional)*" if show_text == "optional" else " *(required)*"
            st.markdown(label)
            cur_text = card.get("ability_text", "")
            text_val = st.text_area(
                "Full card text",
                value=cur_text,
                height=120,
                key=f"text_{card['slug']}",
                label_visibility="collapsed",
            )

        # ── Save ──
        st.markdown("---")
        if st.button("💾 Save card", type="primary", key=f"save_{card['slug']}"):
            # Echo cost
            if fields.get("echo_cost"):
                if cost_set:
                    cards[db_idx]["echo_cost"] = cost_val
                elif "echo_cost" in cards[db_idx]:
                    del cards[db_idx]["echo_cost"]

            # Skills
            if show_skills:
                # Apply edits
                final_skills = list(edited_skills)

                # Add new skill if provided
                if new_skill_input.strip():
                    final_skills.append(
                        {
                            "name": new_skill_input.strip(),
                            "level": add_level,
                        }
                    )

                cards[db_idx]["skills"] = final_skills if final_skills else []
                if not final_skills and "skills" in cards[db_idx]:
                    del cards[db_idx]["skills"]

                # Update taxonomy (merge per-level descriptions)
                for sname, sdata in skills_to_save_to_taxonomy.items():
                    if sname not in taxonomy:
                        taxonomy[sname] = {"ap_cost": sdata["ap_cost"], "levels": {}}
                    taxonomy[sname]["ap_cost"] = sdata["ap_cost"]
                    if "levels" not in taxonomy[sname]:
                        taxonomy[sname]["levels"] = {}
                    taxonomy[sname]["levels"][sdata["level_key"]] = sdata["level_desc"]

                # Save new skill to taxonomy with its details
                if new_skill_input.strip():
                    sn = new_skill_input.strip()
                    if sn not in taxonomy:
                        taxonomy[sn] = {"ap_cost": add_ap, "levels": {}}
                    taxonomy[sn]["ap_cost"] = add_ap
                    if "levels" not in taxonomy[sn]:
                        taxonomy[sn]["levels"] = {}
                    taxonomy[sn]["levels"][str(add_level)] = add_desc.strip() if add_desc else ""

            # Full text
            if show_text:
                if text_val.strip():
                    cards[db_idx]["ability_text"] = text_val.strip()
                elif "ability_text" in cards[db_idx]:
                    del cards[db_idx]["ability_text"]

            # Persist
            save_db(db)
            save_taxonomy(taxonomy)
            st.session_state.db = db
            st.session_state.taxonomy = taxonomy
            st.success(f"Saved {card['name']}!")
            st.rerun()


def page_skill_taxonomy():
    """Skill taxonomy review and editing page."""
    st.title("Skill Taxonomy Review")

    taxonomy = st.session_state.taxonomy
    db = st.session_state.db
    cards = db["cards"]

    # Build index: which cards use each skill (and at which levels)
    skill_usage = {}
    for c in cards:
        for s in c.get("skills", []):
            key = s["name"]
            if key not in skill_usage:
                skill_usage[key] = []
            skill_usage[key].append((c["name"], c["card_type"], s.get("level", 1)))

    # ── Sidebar filters ──
    st.sidebar.header("Filters")
    show_mode = st.sidebar.radio(
        "Show",
        ["All", "Incomplete (missing descriptions)", "Incomplete (missing AP cost)", "Unused (not on any card)"],
    )

    skill_names = sorted(taxonomy.keys(), key=str.lower)

    # Apply filter
    if show_mode == "Incomplete (missing descriptions)":
        skill_names = [
            n
            for n in skill_names
            if not taxonomy[n].get("levels", {}) or any(not desc for desc in taxonomy[n].get("levels", {}).values())
        ]
    elif show_mode == "Incomplete (missing AP cost)":
        skill_names = [n for n in skill_names if taxonomy[n].get("ap_cost") is None]
    elif show_mode == "Unused (not on any card)":
        skill_names = [n for n in skill_names if n not in skill_usage]

    # Progress
    st.sidebar.markdown("---")
    st.sidebar.subheader("Progress")
    all_names = sorted(taxonomy.keys())
    ap_defined = sum(1 for n in all_names if taxonomy[n].get("ap_cost") is not None)
    st.sidebar.metric("AP cost defined", f"{ap_defined}/{len(all_names)}")

    total_levels = sum(len(taxonomy[n].get("levels", {})) for n in all_names)
    levels_defined = sum(sum(1 for desc in taxonomy[n].get("levels", {}).values() if desc) for n in all_names)
    st.sidebar.metric("Level descriptions filled", f"{levels_defined}/{total_levels}")

    used_count = sum(1 for n in all_names if n in skill_usage)
    st.sidebar.metric("Skills used on cards", f"{used_count}/{len(all_names)}")

    # ── Main area ──
    st.caption(f"Showing {len(skill_names)} of {len(taxonomy)} skills")

    if not skill_names:
        st.success("All skills matching the filter are complete!")
        return

    # Skill selector
    if "skill_idx" not in st.session_state:
        st.session_state.skill_idx = 0

    # Resolve target skill name after rename/save
    if "skill_target" in st.session_state:
        target = st.session_state.pop("skill_target")
        with contextlib.suppress(ValueError):
            st.session_state.skill_idx = skill_names.index(target)

    selected_idx = st.selectbox(
        "Select skill",
        range(len(skill_names)),
        index=min(st.session_state.skill_idx, len(skill_names) - 1),
        format_func=lambda i: skill_names[i],
    )
    st.session_state.skill_idx = selected_idx

    # Navigation
    nav_cols = st.columns([1, 1, 8])
    with nav_cols[0]:
        if st.button("← Prev") and selected_idx > 0:
            st.session_state.skill_idx = selected_idx - 1
            st.rerun()
    with nav_cols[1]:
        if st.button("Next →") and selected_idx < len(skill_names) - 1:
            st.session_state.skill_idx = selected_idx + 1
            st.rerun()

    st.markdown("---")

    sname = skill_names[selected_idx]
    entry = taxonomy[sname]
    levels = entry.get("levels", {})

    # ── Skill header ──
    st.subheader(sname)

    # Show which cards use this skill
    usages = skill_usage.get(sname, [])
    if usages:
        usage_lines = [f"{cname} ({ctype}, lvl {lvl})" for cname, ctype, lvl in usages]
        st.caption(f"Used by: {', '.join(usage_lines)}")
    else:
        st.caption("Not used by any card")

    # ── Skill name ──
    new_name = st.text_input("Skill name", value=sname, key=f"tax_name_{sname}")

    # ── AP cost ──
    cur_ap = entry.get("ap_cost")
    ap_cols = st.columns([2, 1])
    with ap_cols[0]:
        ap_val = st.number_input(
            "AP cost",
            min_value=0,
            max_value=10,
            value=cur_ap if cur_ap is not None else 0,
            step=1,
            key=f"tax_ap_{sname}",
            help="0 = passive / no AP cost",
        )
    with ap_cols[1]:
        ap_set = st.checkbox(
            "AP confirmed",
            value=cur_ap is not None,
            key=f"tax_ap_set_{sname}",
        )

    st.markdown("---")

    # ── Levels ──
    st.markdown("**Levels**")
    sorted_levels = sorted(levels.keys(), key=lambda k: int(k))
    edited_levels = {}

    for lv in sorted_levels:
        desc = levels[lv]
        with st.expander(f"Level {lv}" + (" ✓" if desc else " ⚠ empty"), expanded=not desc):
            new_desc = st.text_area(
                f"Description for level {lv}",
                value=desc,
                height=80,
                key=f"tax_lv_{sname}_{lv}",
            )
            remove = st.checkbox("Remove this level", key=f"tax_rm_{sname}_{lv}")
            if not remove:
                edited_levels[lv] = new_desc.strip()

    # Add new level
    st.markdown("**Add level**")
    add_cols = st.columns([1, 3])
    with add_cols[0]:
        # Suggest next level number
        existing = [int(k) for k in levels] if levels else [0]
        add_lv = st.number_input(
            "Level",
            min_value=1,
            max_value=20,
            value=max(existing) + 1,
            key=f"tax_add_lv_{sname}",
        )
    with add_cols[1]:
        add_desc = st.text_area(
            f"Description for level {add_lv}",
            value="",
            height=80,
            key=f"tax_add_desc_{sname}",
        )

    # ── Save ──
    st.markdown("---")
    if st.button("💾 Save skill", type="primary", key=f"tax_save_{sname}"):
        # Guard: rename collision
        if new_name.strip() and new_name.strip() != sname and new_name.strip() in taxonomy:
            st.error(f"Cannot rename to '{new_name.strip()}' — that skill already exists.")
            st.stop()

        # Build final levels dict
        final_levels = dict(edited_levels)
        if add_desc.strip():
            if str(add_lv) in edited_levels:
                st.warning(f"Level {add_lv} already exists — edit it directly instead of adding a duplicate.")
            else:
                final_levels[str(add_lv)] = add_desc.strip()

        # Handle rename
        renamed = False
        if new_name.strip() and new_name.strip() != sname:
            old_name = sname
            sname = new_name.strip()
            del taxonomy[old_name]
            for c in cards:
                for s in c.get("skills", []):
                    if s["name"] == old_name:
                        s["name"] = sname
            renamed = True

        # Save entry
        taxonomy[sname] = {
            "ap_cost": ap_val if ap_set else None,
            "levels": final_levels,
        }

        # Persist
        save_taxonomy(taxonomy)
        if renamed:
            save_db(db)
        st.session_state.taxonomy = taxonomy
        st.session_state.db = db
        st.session_state.skill_target = sname
        st.success(f"Saved {sname}!")
        st.rerun()


def main():
    st.set_page_config(page_title="Malediction Card Editor", layout="wide")

    # Load data
    if "db" not in st.session_state:
        st.session_state.db = load_db()
    if "taxonomy" not in st.session_state:
        st.session_state.taxonomy = load_taxonomy()

    # Page selector
    page = st.sidebar.radio("Page", ["Card Editor", "Skill Taxonomy"], key="page_select")

    if page == "Card Editor":
        page_card_editor()
    else:
        page_skill_taxonomy()


if __name__ == "__main__":
    main()

# Resolve the agent family and the scope into concrete filesystem paths.
#
# Sourced, never executed. Reads the globals TARGET, SCOPE, FLAT, HOME_DIR and
# REPO_ROOT, and sets SCOPE_NOTE, SKILLS_DIR, INSTRUCTION_FILE and SETTINGS_FILE.
#
# SCOPE_FALLBACK_NOTE is the message used when a target has no personal paths
# and the caller has to fall back to project scope.

resolve_scope_paths() {
  # ONE rule for the installer and the uninstaller: an empty --scope means
  # project scope for every host.  A global install silently changes every
  # repository's agent behaviour, so personal scope is an explicit choice.
  if [ -z "$SCOPE" ]; then SCOPE="project"; fi
  case "$SCOPE" in
    personal|project) ;;
    *) die "unknown --scope '$SCOPE' (personal|project)" ;;
  esac

  SCOPE_NOTE=""
  local p_skill_dir p_instr_file
  p_skill_dir=$(route_field "$TARGET" personal_skill_dir)
  p_instr_file=$(route_field "$TARGET" personal_instruction_file)
  [ "$p_skill_dir" = "null" ] && p_skill_dir=""
  [ "$p_instr_file" = "null" ] && p_instr_file=""

  if [ "$SCOPE" = "personal" ]; then
    if [ -n "$p_skill_dir" ] && [ -n "$p_instr_file" ]; then
      SKILLS_DIR=$(resolve_under "$HOME_DIR" "$p_skill_dir")
      INSTRUCTION_FILE=$(resolve_under "$HOME_DIR" "$p_instr_file")
    else
      SCOPE_NOTE="personal scope is not supported for '$TARGET'"
      [ -n "${SCOPE_FALLBACK_REASON:-}" ] && SCOPE_NOTE="$SCOPE_NOTE ($SCOPE_FALLBACK_REASON)"
      SCOPE_NOTE="$SCOPE_NOTE; falling back to project scope."
      SCOPE="project"
      SKILLS_DIR=$(resolve_under "$REPO_ROOT" "$(route_field "$TARGET" skill_dir)")
      INSTRUCTION_FILE=$(resolve_under "$REPO_ROOT" "$(route_field "$TARGET" instruction_file)")
    fi
  else
    SKILLS_DIR=$(resolve_under "$REPO_ROOT" "$(route_field "$TARGET" skill_dir)")
    INSTRUCTION_FILE=$(resolve_under "$REPO_ROOT" "$(route_field "$TARGET" instruction_file)")
  fi

  local settings_base settings_file
  if [ "$SCOPE" = "personal" ]; then settings_base="$HOME_DIR"; else settings_base="$REPO_ROOT"; fi
  settings_file=$(route_field "$TARGET" personal_settings_file)
  [ -n "$settings_file" ] || settings_file=$(route_field "$TARGET" settings_file)
  if [ -n "$settings_file" ]; then
    SETTINGS_FILE=$(resolve_under "$settings_base" "$settings_file")
  else
    SETTINGS_FILE="$settings_base/.claude/settings.json"
  fi
}

#!/usr/bin/env bash
# 振る舞いの視覚確認: 本物のアクションを呼んで生んだ状態を連番 PNG（フィルムストリップ）化して開く。
# .app 起動も Peekaboo も不要。fixture（preview-gallery.sh）と違い、アクションの回帰を画で拾う。
#
#   引数なし          → 全 flow を撮る（クラス全体）
#   引数（flow 名）   → その 1 本だけ撮る（例: palette_drill）
set -euo pipefail
cd "$(dirname "$0")/.."

# 有効な flow 名（= テストメソッドの担当 flow）。snake_case のまま PNG 接頭辞でもある。
FLOWS="window_main window_pin tab_add_menu job_tabs help_harness_shortcuts link_hover editor_link_hover harness_link_hover faces_overlay editor_search editor_scm editor_scm_layers editor_scm_actions editor_scm_commit editor_scm_changed_files editor_scm_sections editor_scm_overlap editor_scm_stage editor_scm_commits editor_git_failure editor_pr editor_pr_status editor_pr_comments editor_pr_reply editor_pr_changed_files editor_pr_overview_list editor_pr_commits editor_marks editor_decor editor_rows editor_diff editor_diff_divider editor_diff_characters editor_diff_single_line editor_diff_list editor_line_select editor_overview editor_minimap_width editor_find editor_occurrences editor_multi_cursor editor_shell editor_shell_narrow editor_narrow editor_shell_reveal editor_shell_open_files editor_bar_narrowing editor_rendered editor_rendered_remote editor_rendered_svg editor_rendered_bar editor_dock editor_sidebar_scrollbar palette_nav palette_drill settings_palette settings_palette_override settings_palette_agent_empty settings_palette_sound settings_palette_login_item settings_palette_remote_access settings_palette_remote_access_push_key settings_palette_relay settings_palette_agent_commands settings_palette_harness_instructions settings_palette_harness_shared_rules settings_palette_harness_fallback settings_palette_harness_approval_policy settings_palette_harness_adapters settings_palette_harness_prompt_preview settings_palette_harness_repository_trust settings_palette_harness_plugins settings_palette_harness_plugin_registration settings_palette_harness_standalone onboarding_install completion_scroll workspace_filter workspace_glyph_runs workspace_live_status workspace_rename workspace_home home_send home_send_long home_tips worktree_pane worktree_retry worktree_branch_name worktree_github worktree_filter_keys worktree_github_search clean_branch clean_selection refresh update_states menubar_arrival menubar_arrival_first menubar_dismiss menubar_job_wait job_list palette_low_window closed_agents new_branch_base harness_stream_logs harness_session_navigation harness_turn_jump harness_inquiry_flow harness_composer_flow harness_palettes_flow harness_model_fetch_flow harness_model_pair_flow harness_next_turn_model_flow harness_effort_flow harness_conversation_effort_flow harness_approval_policy_palette_flow harness_approval_policy_dock_flow harness_handoff_divider_flow harness_auto_fallback_flow harness_live_activity_flow harness_job_steps_flow harness_work_group_flow harness_copy_flow harness_open_file_flow harness_local_link_flow harness_turn_spine_flow harness_keyboard_scroll harness_search harness_text_zoom harness_file_drop harness_draft_flow harness_stash_flow harness_queue_flow harness_agentless_child_flow harness_trust_flow harness_rewind_flow"

# flow 名 → テストメソッド名（snake_case を test + PascalCase へ）。BSD/GNU 両対応で awk のみで変換。
to_method() {
  printf '%s\n' "$1" | awk '{
    n = split($0, p, "_"); out = "test"
    for (i = 1; i <= n; i++) out = out toupper(substr(p[i], 1, 1)) substr(p[i], 2)
    print out
  }'
}

usage() {
  echo "usage: $(basename "$0") [flow_name]" >&2
  echo "  引数なし: 全 flow を撮る。flow 名を渡すとその 1 本だけ撮る。" >&2
  echo "  有効な flow 名:" >&2
  for f in $FLOWS; do echo "    $f" >&2; done
}

run() {
  ORBE_FLOWS=1 swift test --filter "$1" 2>&1 \
    | grep -E "\[flow\] wrote|passed|failed|error:" || true
}

if [[ $# -eq 0 ]]; then
  run "DesignFlowSnapshotTests"  # クラス全体 = 全 flow
  open .preview/flows
  exit 0
fi

flow="$1"
for f in $FLOWS; do
  if [[ "$f" == "$flow" ]]; then
    run "DesignFlowSnapshotTests/$(to_method "$flow")\$"
    open .preview/flows/"${flow}"_[0-9][0-9]_*.png
    exit 0
  fi
done

echo "error: unknown flow '$flow'" >&2
usage
exit 1

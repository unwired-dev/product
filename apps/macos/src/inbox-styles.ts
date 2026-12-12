import { radius, spacing } from '@private-email/mail-core/theme';
import { StyleSheet } from 'react-native';

import { textStyles } from './theme.ts';

export const listWidth = 340;

// The Mac list: a 340pt column with a left-aligned title, 6pt row margins and 13pt rows under
// centered day dividers.
export const styles = StyleSheet.create({
  fill: { flex: 1 },
  // The list column beside the reader, under the floating search bar that spans both.
  panes: { flex: 1, flexDirection: 'row' },
  column: { width: listWidth, borderRightWidth: StyleSheet.hairlineWidth },
  // With the sidebar hidden, the window controls' row: its toggle follows AppKit's controls,
  // centered 26pt down, and the heading starts below it as in the Figma narrow window.
  controls: {
    height: 40,
    paddingTop: spacing.m,
    flexDirection: 'row',
    alignItems: 'center',
    paddingLeft: 84,
  },
  headingRow: { flexDirection: 'row', alignItems: 'flex-start' },
  // The frames' List Header: the title 22pt down, centred on the Select button, and the
  // subtitle 9pt under it.
  heading: {
    flex: 1,
    gap: 9,
    paddingHorizontal: 14,
    paddingTop: 22,
    paddingBottom: 10,
  },
  title: { ...textStyles.title3Emphasized },
  subtitle: { flexDirection: 'row' },
  subtitleText: { ...textStyles.subheadline, flexShrink: 1 },
  subtitleLabel: { flexShrink: 1 },
  // Top Hits and Save Search…, 10pt below the heading in the frames.
  saveSearchRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    paddingHorizontal: 14,
    paddingBottom: 10,
  },
  topHits: { ...textStyles.subheadlineEmphasized },
  // Save Search…'s 28pt Action target around its 16pt label, which keeps its place.
  saveSearchTarget: { marginVertical: -6 },
  // Rows scroll under the floating bar.
  list: {
    paddingHorizontal: 6,
    paddingBottom: 56,
    flexGrow: 1,
  },
  listFooter: { flexGrow: 1 },
  // The 2pt focus ring sits inside the design's 8/9/22/12pt row insets.
  row: {
    paddingTop: 6,
    paddingBottom: 7,
    paddingLeft: 20,
    paddingRight: 10,
    gap: 1,
    borderWidth: 2,
    borderRadius: radius.row,
    borderCurve: 'continuous',
  },
  // While selecting, each message row's selection circle in the 24pt before it, centred on the row,
  // as the Bulk Selection frame draws it; date dividers keep the rows' leading edge.
  selecting: { flexDirection: 'row', alignItems: 'center', gap: 6 },
  selectingRow: { flex: 1 },
  // The frame's 15pt circle in its 18pt slot.
  selectCircle: { width: 18, height: 18 },
  selectingDivider: { paddingLeft: 24 },
  separator: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: 0,
    height: StyleSheet.hairlineWidth,
  },
  // A Draft row's rule spans the frames' full row, under the focus ring's 2pt border.
  draftSeparator: { left: -2, right: -2, bottom: -2 },
  rowHeading: { flexDirection: 'row', alignItems: 'center', gap: spacing.xs },
  sender: { ...textStyles.body, flex: 1 },
  date: { ...textStyles.subheadline, flexShrink: 1 },
  subject: { ...textStyles.body },
  unread: {
    position: 'absolute',
    left: 6,
    top: 11,
    width: 8,
    height: 8,
    borderRadius: 4,
  },
  preview: { ...textStyles.body },
  divider: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10,
    paddingTop: 14,
    paddingBottom: spacing.s,
    paddingHorizontal: 10,
  },
  dividerLine: { flex: 1, height: StyleSheet.hairlineWidth },
  dividerLabel: { ...textStyles.subheadline, alignSelf: 'center' },
  skeleton: {
    gap: spacing.s,
    paddingTop: spacing.m,
    paddingBottom: 14,
    paddingLeft: 22,
    paddingRight: spacing.m,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  skeletonBar: { height: 9, borderRadius: 4.5 },
  empty: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    gap: 6,
    paddingHorizontal: spacing.xl,
  },
  emptyIcon: { marginBottom: spacing.m },
  emptyTitle: { ...textStyles.title3Emphasized, alignSelf: 'center' },
  emptyText: { ...textStyles.body, textAlign: 'center' },
  emptyAction: { marginTop: spacing.xl },
  notices: { gap: spacing.s, paddingHorizontal: 14 },
  footer: { ...textStyles.subheadline, padding: spacing.xl },
  // Within the rows' 22pt leading inset, the spinner and its text 10pt apart.
  downloading: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: 10,
    paddingVertical: 14,
    paddingLeft: 22,
    paddingRight: spacing.m,
  },
  downloadingText: { flex: 1, gap: 2 },
  downloadingTitle: { ...textStyles.bodyEmphasized },
  downloadingDetail: { ...textStyles.subheadline },
  notice: { ...textStyles.body, padding: spacing.xl },
  // The text action's own target supplies the rest of a notice's height.
  noticeAction: { paddingHorizontal: spacing.xl, paddingVertical: spacing.m },
  mailbox: { ...textStyles.subheadline },
});

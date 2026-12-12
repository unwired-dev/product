import {
  ipadListScale,
  radius,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { Platform, StyleSheet } from 'react-native';

import { textStyles } from './theme.ts';

export const ipad = Platform.OS === 'ios' && Platform.isPad;
export const emptySymbolSize = ipad ? 36 * ipadListScale : 45;
const scale = ipad ? ipadListScale : 1;
// iPad's gutter for a selecting row's circle.
export const selectionGutter = 24 * scale;
const body = ipad ? typography.ipadList.body : textStyles.subheadline;
const subheadline = ipad
  ? typography.ipadList.subheadline
  : textStyles.subheadline;

// The list's insets around its rows.
const listSide = ipad ? 6 * scale : spacing.l;
const listTop = ipad ? 0 : 12 + spacing.s;

// The bar's title keeps clear of its 44pt Back, and of the same width at the trailing edge.
export const barInset = spacing.l + 44 + spacing.m;
// The same with More (…) beside Back, as the Inbox's bar shows it.
export const barMenuInset = barInset + 44 + spacing.m;

// iPad keeps the scaled Mac list recipe in both orientations; iPhone uses its touch layout.
export const styles = StyleSheet.create({
  fill: { flex: 1 },
  searchField: { flex: 1, flexDirection: 'row' },
  heading: {
    flexDirection: 'row',
    alignItems: ipad ? 'flex-start' : 'center',
    gap: spacing.s,
    paddingHorizontal: ipad ? 14 * scale : spacing.l,
    paddingTop: ipad ? 10 * scale : spacing.xs,
    paddingBottom: ipad ? 10 * scale : spacing.m,
  },
  headingText: { flex: 1, alignItems: ipad ? 'flex-start' : 'center' },
  barTitle: { position: 'absolute', alignItems: 'center' },
  barCount: { paddingBottom: spacing.s },
  // iPad's command input takes its own row above the heading, across the list column as the
  // frames place it, so the heading's top padding is the gap beneath it.
  commandRow: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    marginHorizontal: 14 * scale,
    marginTop: spacing.l * scale,
  },
  commands: { flex: 1 },
  // iPad's Select, Done and Select All centre on their row.
  select: { alignSelf: 'center' },
  // The Bulk Selection frames set Done 3pt from the command input.
  selectDone: { marginLeft: 3 - spacing.s },
  title: {
    ...(ipad ? typography.ipadList.title3Emphasized : textStyles.headline),
  },
  subtitle: {
    flexDirection: 'row',
    justifyContent: ipad ? 'flex-start' : 'center',
  },
  subtitleText: {
    ...(ipad ? typography.ipadList.subheadline : textStyles.caption1),
    flexShrink: 1,
  },
  // Search's scope, under the search field.
  segments: {
    marginHorizontal: spacing.l,
    marginTop: spacing.xs,
    marginBottom: spacing.s,
  },
  resultsHeader: {
    ...(ipad ? typography.ipadList.subheadline : textStyles.footnote),
    fontWeight: '600',
    paddingTop: spacing.s,
    paddingBottom: ipad ? 10 * scale : spacing.xs,
    paddingHorizontal: ipad ? 8 * scale : spacing.xs,
  },
  // The iPhone frames set a Saved Search's heading in line with the senders, 26pt above the first.
  savedSearchHeader: ipad
    ? {}
    : { paddingLeft: 18, paddingBottom: spacing.xs + 3 },
  // Rows scroll under the floating bar. The iPhone frames open the list with 20pt above its first
  // divider.
  list: {
    paddingHorizontal: listSide,
    paddingTop: listTop,
    paddingBottom: 72,
    flexGrow: 1,
  },
  listFooter: { flexGrow: 1 },
  // The capsule's own room stretches across the notices, as it did without this wrapper.
  listNotice: { alignSelf: 'stretch' },
  // The hint and notices lead the list's content at the full width and place they had above it.
  listLead: {
    marginHorizontal: -listSide,
    marginTop: -listTop,
    paddingBottom: listTop,
  },
  // iPhone rows stand 8pt apart, their hairline 2pt above the next row, outside the row's menu
  // preview.
  rowSpacing: { marginBottom: ipad ? 0 : spacing.s },
  // The design's 10/12/18pt row insets. iPad's rows end in their separator's own 1pt band, scaled,
  // as the frames' 79.4pt rows do.
  row: {
    paddingTop: ipad ? 8 * scale : 10,
    paddingBottom: ipad ? 10 * scale : 12,
    paddingLeft: ipad ? 22 * scale : 18,
    paddingRight: ipad ? spacing.m * scale : 2,
    gap: ipad ? scale : 2,
    borderRadius: radius.row * scale,
    borderCurve: 'continuous',
  },
  // While selecting on iPhone, the selection circle leads the row, before the unread dot and text,
  // as the Select Messages frames draw them.
  // A selected row's quiet fill takes their 14pt corners.
  // On iPad the circle leads a 24pt gutter before the row, which keeps its insets and
  // corners, as the Bulk Selection frames draw it (#3547).
  rowSelecting: ipad
    ? { marginLeft: selectionGutter }
    : { paddingLeft: 50, borderRadius: 14 },
  // A selected iPhone row's 1pt edge takes a point of its bottom inset.
  rowChecked: ipad ? {} : { borderBottomWidth: 1, paddingBottom: 11 },
  selectionCircle: ipad
    ? {
        position: 'absolute',
        left: -selectionGutter,
        width: 18 * scale,
        top: 0,
        bottom: 0,
        alignItems: 'center',
        justifyContent: 'center',
      }
    : { position: 'absolute', left: 16, top: 14 },
  // The iPhone row's lifted preview: the card's 16pt insets on both sides.
  rowPreview: { paddingLeft: spacing.l, paddingRight: spacing.l },
  // The frames draw the separator across the row's full width.
  separator: {
    position: 'absolute',
    left: 0,
    right: 0,
    bottom: ipad ? 0 : 2 - spacing.s,
    height: StyleSheet.hairlineWidth,
  },
  // iPad's seam between two selected rows, across the row's full width.
  seam: { position: 'absolute', left: 0, right: 0, bottom: 0, height: scale },
  rowHeading: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: ipad ? 4 * scale : 6,
  },
  // At accessibility text sizes the sender takes the full width, its pin and date beneath it.
  rowHeadingWrap: { flexWrap: 'wrap' },
  sender: { ...(ipad ? body : textStyles.headline), flex: 1 },
  senderWrap: { flexBasis: '100%' },
  date: { ...subheadline, flexShrink: 1 },
  subject: { ...body },
  // A search's matched words.
  match: { fontWeight: '600' },
  unread: {
    position: 'absolute',
    left: ipad ? 8 * scale : 2,
    top: ipad ? 13 * scale : 17,
    width: ipad ? 8 * scale : 9,
    height: ipad ? 8 * scale : 9,
    borderRadius: ipad ? 4 * scale : 4.5,
  },
  unreadSelecting: ipad ? {} : { left: 38 },
  preview: { ...body },
  divider: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: 10 * scale,
    paddingTop: ipad ? 14 * scale : spacing.l,
    paddingBottom: ipad ? spacing.s * scale : 10 + spacing.s,
    paddingHorizontal: ipad ? 10 * scale : spacing.xs,
  },
  dividerSelecting: ipad ? { marginLeft: selectionGutter } : {},
  dividerLine: { flex: 1, height: StyleSheet.hairlineWidth },
  dividerLabel: {
    ...(ipad ? typography.ipadList.subheadline : textStyles.footnote),
    fontWeight: '600',
  },
  skeleton: {
    gap: ipad ? spacing.s * scale : 9,
    paddingTop: ipad ? spacing.m * scale : 14,
    paddingBottom: ipad ? 14 * scale : spacing.l,
    paddingLeft: ipad ? 22 * scale : 18,
    paddingRight: ipad ? spacing.m * scale : 0,
    borderBottomWidth: StyleSheet.hairlineWidth,
  },
  skeletonBar: {
    height: ipad ? 9 * scale : 11,
    borderRadius: ipad ? 4.5 * scale : 5.5,
  },
  empty: {
    flex: 1,
    alignItems: 'center',
    justifyContent: 'center',
    gap: 6 * scale,
    paddingHorizontal: spacing.xl,
  },
  emptyIcon: { marginBottom: ipad ? spacing.m * scale : 14 },
  emptyTitle: {
    ...(ipad
      ? typography.ipadList.title3Emphasized
      : textStyles.title3Emphasized),
  },
  emptyText: { ...body, textAlign: 'center' },
  // With the stack's gaps, 16pt more separate the message from its action.
  emptyAction: { marginTop: spacing.l },
  // Search's No Results and Searching: centred on iPhone; on iPad at the top of the list, 132pt
  // and 40pt down, as their frames draw them.
  searchState: {
    flexGrow: 1,
    alignItems: 'center',
    justifyContent: ipad ? 'flex-start' : 'center',
    paddingTop: ipad ? spacing.xxxl : 0,
    paddingHorizontal: ipad ? 32 : spacing.xl,
  },
  noResults: { paddingTop: ipad ? 132 : 0 },
  // iPhone uses the Profile Locked recipe's 68pt icon tile; iPad the bare glyph.
  noResultsTile: {
    width: 68,
    height: 68,
    alignItems: 'center',
    justifyContent: 'center',
    marginBottom: spacing.xxl,
    borderRadius: 18,
    borderCurve: 'continuous',
  },
  noResultsGlyph: { marginBottom: 18 },
  noResultsTitle: { marginBottom: ipad ? 4 : 10 },
  searchingIndicator: { marginBottom: ipad ? 10 : spacing.xxl },
  // iPhone's lines wrap at the frames' 300pt.
  searchStateText: ipad ? {} : { maxWidth: 300 },
  notices: { gap: spacing.s, paddingHorizontal: spacing.l },
  footer: { ...textStyles.footnote, padding: spacing.xl },
  // Within the rows' leading inset, the spinner and its text 12pt apart (10pt scaled on iPad).
  downloading: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: ipad ? 10 * scale : spacing.m,
    paddingVertical: ipad ? 14 * scale : spacing.l,
    paddingLeft: ipad ? 22 * scale : 18,
    paddingRight: ipad ? spacing.m * scale : spacing.m,
  },
  downloadingText: { flex: 1, gap: 2 * scale },
  downloadingTitle: {
    ...(ipad ? body : textStyles.subheadline),
    fontWeight: '600',
  },
  downloadingDetail: {
    ...(ipad ? typography.ipadList.subheadline : textStyles.footnote),
  },
  notice: { ...textStyles.body, padding: spacing.xl },
  // The text action's own target supplies the rest of a notice's height.
  noticeAction: {
    alignSelf: 'stretch',
    paddingHorizontal: spacing.xl,
    paddingVertical: spacing.s,
  },
  searchAction: { minHeight: 44, justifyContent: 'center' },
  mailbox: { ...textStyles.footnote },
});

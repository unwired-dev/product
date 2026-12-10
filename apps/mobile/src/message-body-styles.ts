import {
  ipadListScale,
  radius,
  spacing,
  typography,
} from '@private-email/mail-core/theme';
import { StyleSheet } from 'react-native';

import { ipad } from './inbox-styles.ts';
import { textStyles } from './theme.ts';

export const styles = StyleSheet.create({
  assistance: { flexDirection: 'row', flexWrap: 'wrap', gap: spacing.xl },
  // The reader's content gap already separates the body from the message header.
  body: { gap: spacing.l },
  // Show and Hide Quoted Text: Footnote Emphasized, as the approved Thread frame draws it (#3619).
  quotedToggle: { ...textStyles.footnote, fontWeight: '600' },
  // The frame draws its text 10pt below the body: the 44pt target starts at the body's end, its
  // label 10pt down.
  quoted: { marginTop: -spacing.l },
  quotedTarget: { justifyContent: 'flex-start', paddingTop: 10 },
  // iPhone's Thread frame sets message text in Body 17/22; iPad keeps the Reading pane's.
  paragraph: ipad ? textStyles.reading.body : textStyles.body,
  secondary: { ...textStyles.subheadline },
  actions: { flexDirection: 'row', flexWrap: 'wrap', gap: spacing.xl },
  attachments: {
    gap: spacing.s,
    paddingTop: spacing.l,
    borderTopWidth: StyleSheet.hairlineWidth,
  },
  attachmentList: { flexDirection: 'row', flexWrap: 'wrap', gap: spacing.s },
  attachment: {
    flexDirection: 'row',
    alignItems: 'center',
    gap: spacing.s,
    maxWidth: '100%',
    paddingHorizontal: spacing.m,
    paddingVertical: spacing.s,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  attachmentText: { flexShrink: 1, gap: 2 },
  attachmentName: { ...textStyles.subheadlineEmphasized },
  link: { textDecorationLine: 'underline' },
  rich: { width: '100%' },
  hidden: { opacity: 0 },
  fill: { flex: 1 },
  // The iPhone frame centres the indicator above its caption in the reader's empty space.
  loading: {
    flexGrow: 1,
    alignItems: 'center',
    justifyContent: 'center',
    gap: spacing.xl + spacing.xs,
    paddingVertical: 2 * spacing.xl,
  },
  // The iPad frame: the caption, then still lines where the text will appear.
  downloading: { gap: 14 * ipadListScale },
  caption: { flexDirection: 'row', alignItems: 'center', gap: 7 },
  captionText: { ...typography.ipadList.subheadline },
  placeholders: { gap: 13.3 },
  placeholder: { height: 12, borderRadius: 6 },
  // The Schedule Banner recipe, which the iPad frame draws at 1.15×.
  // The iPhone frames draw it 8pt from the screen's edges, wider than the reader's 24pt column.
  banner: {
    marginHorizontal: spacing.s - spacing.xxl,
    alignItems: 'flex-start',
    gap: spacing.xs,
    padding: spacing.m,
    borderRadius: radius.card,
    borderCurve: 'continuous',
  },
  padBanner: {
    alignItems: 'flex-start',
    gap: spacing.xs * ipadListScale,
    padding: spacing.m * ipadListScale,
    borderRadius: radius.card * ipadListScale,
    borderCurve: 'continuous',
  },
  // A banner's buttons, 8pt apart; their 44pt touch targets reach into its padding, so the
  // capsules keep the frame's rhythm.
  bannerActions: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: spacing.s,
    marginVertical: -(44 - 28) / 2,
  },
  padBannerActions: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: spacing.s * ipadListScale,
    marginVertical: -(44 - 28 * ipadListScale) / 2,
  },
  // A system alert's anchor takes no room in the banner.
  alertAnchor: { position: 'absolute' },
  // The Unsubscribe banner's lines as its Schedule Banner frames set them (#2985); on iPhone it
  // sits 4pt lower under the subject, and on iPad 1.5pt lower. The frames set the lines without the
  // system font's own -0.08pt (13pt) and -0.23pt (15pt) tracking.
  unsubscribeBanner: { marginTop: spacing.xs },
  unsubscribeTitle: { lineHeight: 13, letterSpacing: 0.08 },
  unsubscribeText: {
    lineHeight: 16,
    marginTop: spacing.xs,
    letterSpacing: 0.08,
  },
  padUnsubscribeBanner: { marginTop: 1.5 },
  padUnsubscribeTitle: { lineHeight: 15, letterSpacing: 0.23 },
  padUnsubscribeText: {
    marginTop: spacing.xs * ipadListScale,
    letterSpacing: 0.23,
  },
  marker: { flexDirection: 'row', alignItems: 'center', gap: spacing.xs },
  bannerTitle: { ...textStyles.footnote, fontWeight: '500' },
  bannerText: { ...textStyles.footnote },
  padBannerTitle: { ...typography.ipadList.body, fontWeight: '500' },
  padBannerText: { ...typography.ipadList.body },
});

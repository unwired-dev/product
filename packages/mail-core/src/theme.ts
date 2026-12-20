// The design tokens ("Graphite & Cinnabar"); each client picks its platform's type ramp.
// test/theme.test.ts checks them against the Figma file's variables.
export const spacing = { xs: 4, s: 8, m: 12, l: 16, xl: 20, xxl: 24, xxxl: 40 };

// The iPad Inbox frames scale the Mac list recipe by 1.15; type rounds to whole points.
export const ipadListScale = 1.15;

export const radius = {
  control: 6,
  row: 7,
  card: 10,
  // A Mac Writing tools card, as its #806 frames draw it.
  cardMac: 12,
  menu: 12,
  formatPanel: 34,
  closeQuestion: 36,
  alertMac: 22,
  alertTouch: 32,
  // The iPhone and iPad invitation card.
  touchCard: 18,
  // An iPhone system menu and its rows.
  touchMenu: 24,
  touchMenuItem: 14,
  // An invitation card's status badge, such as Cancelled.
  badgeMac: 4,
  badgeTouch: 8,
  window: 16,
  // iPad Sign In's deep brand panel.
  brandPanel: 24,
  // iPad's centred setup sheet, as Add a Mailbox draws it.
  ipadSheet: 22 * ipadListScale,
  bubble: 20,
  chip: 14,
  mailboxGroup: 22,
  // iPhone's Profile Switcher above the Mailboxes groups.
  profileSwitcher: 14,
  // iPhone's Move to… sheet: its search field.
  searchField: 18,
  settingsDetail: 17,
  // The Mac selection pane's symbol tile.
  paneTile: 16,
};

export const palette = {
  light: {
    accentFill: '#3A3D44',
    accentFillHover: '#2C2F35',
    accentOnFill: '#FFFFFF',
    accentInk: '#3A3D44',
    // The unread dot; Dark lifts it above the fill for non-text contrast on the content surface.
    accentUnread: '#3A3D44',
    accentSelectionSubtle: 'rgba(58, 61, 68, 0.12)',
    // The iPad Palette frames' outline around the focused command query.
    focusRing: 'rgba(58, 61, 68, 0.32)',
    onDeviceInk: '#A3321F',
    onDeviceSurface: '#FBEEEA',
    brandDeep: '#15171B',
    brandOnDeep: '#FFFFFF',
    brandSeal: '#C2412A',
    brandSealHover: '#AF3823',
    brandOnSeal: '#FFFFFF',
    brandMonogram: '#15171B',
    // The Recovery Key's well on brand deep, alike in Light and Dark.
    brandWell: 'rgba(255, 255, 255, 0.08)',
    brandWellBorder: 'rgba(255, 255, 255, 0.16)',
    // iPhone's Recovery Key actions on brand deep.
    brandAction: 'rgba(255, 255, 255, 0.12)',
    // AA-compliant disabled buttons on brand deep, replacing opacity dimming.
    brandDisabledFill: 'rgba(255, 255, 255, 0.1)',
    brandDisabledInk: '#9A9EA7',
    // Sign in with Apple follows Apple's black and white button styles.
    appleButton: '#000000',
    appleOnButton: '#FFFFFF',
    textPrimary: 'rgba(0, 0, 0, 0.85)',
    textSecondary: '#4F4F54',
    // AA-compliant disabled text on content and disabled fills.
    textDisabled: '#60626A',
    // A grouped row's second line, as the iPhone and iPad Settings Row draws it.
    textDetail: 'rgba(0, 0, 0, 0.6)',
    // Opaque text on a review card's glass, as the #1676 Thank and Reply frames draw it.
    textOnGlass: '#000000',
    // Mac Apple Labels/Secondary (50% black Light / 55% white Dark), outside the Unwired collection.
    labelSecondary: 'rgba(0, 0, 0, 0.5)',
    // A row's disclosure chevron, such as a Trusted Device's.
    labelTertiary: 'rgba(0, 0, 0, 0.25)',
    surfaceContent: '#FFFFFF',
    surfaceSidebar: '#F3F2F5',
    // The iPad's floating sidebar panels, as the frames' glass reads over the content surface.
    surfacePanel: '#F8F8F8',
    // Mac sidebars' glass; Dark backs it so secondary text keeps 4.5:1 over bright desktops.
    materialSidebarBacking: 'transparent',
    surfaceBubble: '#F1F1F4',
    // Behind Mac Liquid Glass controls: the frames' glass fill (#F8F8F8 Light, #1A1A1A Dark), which
    // AppKit's glass cannot tint to, with a tenth of the glass's own light over it, as measured
    // against the frames.
    macGlassFill: '#F8F8F8',
    macGlassOpacity: 0.1,
    // Around and inside that fill, the frames' Liquid Glass - Medium: a 0.5pt rim outside it,
    // darker at the sides, and highlights along the inside of the top and bottom edges. The frames
    // burn and dodge these into the backdrop; these are their measured equivalents in ordinary
    // blending.
    macGlassEdge:
      '-1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.105), 1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.105), 0px -0.5px 0px 0px rgba(0, 0, 0, 0.15), 0px 0.5px 0px 0px rgba(0, 0, 0, 0.15), inset 0px 45px 3px -40px rgba(255, 255, 255, 1), inset 0px -45px 3px -40px rgba(255, 255, 255, 1)',
    // The search field's 40pt glass shows a fainter top seam than the smaller controls.
    macSearchGlassEdge:
      '-1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.105), 1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.105), 0px -0.5px 0px 0px rgba(0, 0, 0, 0.107), 0px 0.5px 0px 0px rgba(0, 0, 0, 0.15), inset 0px 45px 3px -40px rgba(255, 255, 255, 1), inset 0px -45px 3px -40px rgba(255, 255, 255, 1)',
    // The same rim on glass menu panels, whose fill lets AppKit's own rim show through it; Light's
    // bottom seam is darker.
    macPanelGlassEdge:
      '-1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.105), 1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.105), 0px -0.5px 0px 0px rgba(0, 0, 0, 0.15), 0px 0.5px 0px 0px rgba(0, 0, 0, 0.2), inset 0px 45px 3px -40px rgba(255, 255, 255, 1), inset 0px -45px 3px -40px rgba(255, 255, 255, 1)',
    // Glass menu panels, such as the Command Palette: AppKit's glass blurs what lies beneath, and
    // this fill over it lets some of that show through. Over a plain reader the two make the
    // frames' glass fill, as measured: AppKit's glass alone is lighter than the frames' fill.
    // A larger glass card floating over content, as Thank and Reply's review: the frames' rim is a
    // full point darker at the sides, and the glass casts the small controls' shadow.
    macCardGlassShadow:
      '-1px 0px 0px 0px rgba(0, 0, 0, 0.13), 1px 0px 0px 0px rgba(0, 0, 0, 0.13), 0px 2px 8px rgba(0, 0, 0, 0.08)',
    macPanelGlassFill: 'rgba(246, 246, 246, 0.7)',
    // The tint under iPhone and iPad Liquid Glass, measured on iOS 27 so glass over the content
    // surface renders the frames' glass fill: #F8F8F8 in Light, #1A1A1A in Dark.
    glassTint: '#C6C6C6',
    fillQuiet: 'rgba(0, 0, 0, 0.05)',
    // The Mac reader's Unsubscribe banner, opaque as its frames draw it.
    fillBanner: '#F2F2F5',
    // A pop-up button's disc within a grouped row.
    fillControl: 'rgba(0, 0, 0, 0.08)',
    // AA-compliant disabled control fill, paired with textDisabled.
    fillDisabled: 'rgba(58, 61, 68, 0.1)',
    fillTrack: 'rgba(0, 0, 0, 0.09)',
    // Pointer hover washes for rows, controls, chips and sidebar items.
    hoverRow: 'rgba(0, 0, 0, 0.025)',
    hoverSubtle: 'rgba(0, 0, 0, 0.04)',
    hoverQuietFill: 'rgba(0, 0, 0, 0.09)',
    hoverSelectionSubtle: 'rgba(58, 61, 68, 0.18)',
    separator: 'rgba(0, 0, 0, 0.1)',
    statusWarning: '#9A5B00',
    statusSuccess: '#147A36',
    statusDestructive: '#D70015',
    statusDestructiveHoverBg: 'rgba(215, 0, 21, 0.1)',
    statusDestructivePressedBg: 'rgba(215, 0, 21, 0.16)',
    statusDestructiveMenuFill: '#D70015',
    // Glass controls of 48pt or less.
    smallGlassShadow: '0px 2px 8px rgba(0, 0, 0, 0.08)',
    largeGlassShadow: '0px 4px 16px rgba(0, 0, 0, 0.08)',
    menuGlassShadow: '0px 8px 24px rgba(0, 0, 0, 0.16)',
    // The Mac frames' glass menu panels, such as the Command Palette.
    macMenuGlassShadow: '0px 8px 24px rgba(0, 0, 0, 0.16)',
    scrimTouch: 'rgba(0, 0, 0, 0.22)',
    // The Mac frames' backdrop behind alerts and sheets, which AppKit draws itself.
    scrimMac: 'rgba(0, 0, 0, 0.18)',
    // Menus, popovers and sheets, which float above the content.
    menuShadow: '0px 8px 24px rgba(0, 0, 0, 0.16)',
    // The iPad New Message card, which the #2071 frames draw as a 1.15× Mac Sheet.
    cardShadow: '0px 25.3px 80.5px rgba(0, 0, 0, 0.22)',
    // Above the top edge of the Mac composer docked over the reader.
    dockShadow: '0px -2px 5px rgba(0, 0, 0, 0.08)',
    // The Mac toast's glass keeps the material's own shadow, as the frames draw it.
    toastShadow: '0px 2px 8px rgba(0, 0, 0, 0.08)',
    // The Swift client's Command Palette on each platform; the iPad Move picker uses the Mac's.
    macPaletteShadow: '0px 6px 16px rgba(0, 0, 0, 0.06)',
    ipadPaletteShadow: '0px 6px 24px rgba(0, 0, 0, 0.12)',
    iphonePaletteShadow: '0px 10px 30px rgba(0, 0, 0, 0.18)',
    // The Swift iPad setup sheet's shade over its glass, which is lighter than the frame's in Light.
    sheetGlassShade: 'rgba(0, 0, 0, 0.055)',
  },
  dark: {
    accentFill: '#6A6E78',
    accentFillHover: '#717580',
    accentOnFill: '#FFFFFF',
    accentInk: '#C8CBD2',
    accentUnread: '#7A7E88',
    accentSelectionSubtle: 'rgba(200, 203, 210, 0.16)',
    focusRing: 'rgba(106, 110, 120, 0.28)',
    onDeviceInk: '#FF9E88',
    onDeviceSurface: '#3A2420',
    brandDeep: '#15171B',
    brandOnDeep: '#FFFFFF',
    brandSeal: '#C2412A',
    brandSealHover: '#AF3823',
    brandOnSeal: '#FFFFFF',
    brandMonogram: '#6A6E78',
    brandWell: 'rgba(255, 255, 255, 0.08)',
    brandWellBorder: 'rgba(255, 255, 255, 0.16)',
    // iPhone's Recovery Key actions on brand deep.
    brandAction: 'rgba(255, 255, 255, 0.12)',
    brandDisabledFill: 'rgba(255, 255, 255, 0.1)',
    brandDisabledInk: '#9A9EA7',
    appleButton: '#FFFFFF',
    appleOnButton: '#000000',
    textPrimary: 'rgba(255, 255, 255, 0.85)',
    textSecondary: '#B0B0B5',
    textDisabled: '#A2A5AE',
    textDetail: 'rgba(255, 255, 255, 0.6)',
    textOnGlass: '#FFFFFF',
    labelSecondary: 'rgba(255, 255, 255, 0.55)',
    labelTertiary: 'rgba(255, 255, 255, 0.25)',
    surfaceContent: '#1E1E1E',
    surfaceSidebar: '#2A2A2C',
    surfacePanel: '#1A1A1A',
    materialSidebarBacking: 'rgba(42, 42, 44, 0.92)',
    surfaceBubble: '#2C2C2E',
    macGlassFill: '#1A1A1A',
    macGlassOpacity: 0.1,
    // Dark's rim burns to black; a 1pt crest tops a short glow, and the bottom's crest and glow
    // are softer and longer.
    macGlassEdge:
      '-1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.66), 1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.66), 0px -0.5px 0px 0px rgba(0, 0, 0, 1), 0px 0.5px 0px 0px rgba(0, 0, 0, 1), inset 0px 41px 0px -40px rgba(255, 255, 255, 0.162), inset 0px -41px 0px -40px rgba(255, 255, 255, 0.057), inset 0px -40.5px 0px -40px rgba(255, 255, 255, 0.104), inset 0px 40px 7px -40px rgba(255, 255, 255, 0.093), inset 0px -40px 10px -40px rgba(255, 255, 255, 0.136)',
    macSearchGlassEdge:
      '-1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.66), 1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.66), 0px -0.5px 0px 0px rgba(0, 0, 0, 0.36), 0px 0.5px 0px 0px rgba(0, 0, 0, 1), inset 0px 41px 0px -40px rgba(255, 255, 255, 0.162), inset 0px -41px 0px -40px rgba(255, 255, 255, 0.057), inset 0px -40.5px 0px -40px rgba(255, 255, 255, 0.104), inset 0px 40px 7px -40px rgba(255, 255, 255, 0.093), inset 0px -40px 10px -40px rgba(255, 255, 255, 0.136)',
    // On a panel AppKit's rim adds to the crests, so they are fainter, and the top glow is fainter
    // still.
    macPanelGlassEdge:
      '-1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.66), 1.25px 0px 0px -0.75px rgba(0, 0, 0, 0.66), 0px -0.5px 0px 0px rgba(0, 0, 0, 1), 0px 0.5px 0px 0px rgba(0, 0, 0, 1), inset 0px 41px 0px -40px rgba(255, 255, 255, 0.14), inset 0px -41px 0px -40px rgba(255, 255, 255, 0.065), inset 0px 40px 10px -40px rgba(255, 255, 255, 0.05), inset 0px -40px 10px -40px rgba(255, 255, 255, 0.11)',
    macCardGlassShadow:
      '-1px 0px 0px 0px rgba(0, 0, 0, 0.36), 1px 0px 0px 0px rgba(0, 0, 0, 0.36), 0px 2px 8px rgba(0, 0, 0, 0.3)',
    macPanelGlassFill: 'rgba(14, 14, 14, 0.7)',
    glassTint: '#3B3B3B',
    fillQuiet: 'rgba(255, 255, 255, 0.06)',
    fillBanner: '#2B2B2E',
    fillControl: 'rgba(255, 255, 255, 0.07)',
    fillDisabled: 'rgba(255, 255, 255, 0.08)',
    fillTrack: 'rgba(255, 255, 255, 0.16)',
    hoverRow: 'rgba(255, 255, 255, 0.03)',
    hoverSubtle: 'rgba(255, 255, 255, 0.06)',
    hoverQuietFill: 'rgba(255, 255, 255, 0.11)',
    hoverSelectionSubtle: 'rgba(200, 203, 210, 0.22)',
    separator: 'rgba(255, 255, 255, 0.1)',
    statusWarning: '#FFB340',
    statusSuccess: '#40CC66',
    statusDestructive: '#FF6961',
    statusDestructiveHoverBg: 'rgba(255, 105, 97, 0.16)',
    statusDestructivePressedBg: 'rgba(255, 105, 97, 0.24)',
    statusDestructiveMenuFill: '#CF3830',
    smallGlassShadow: '0px 2px 8px rgba(0, 0, 0, 0.3)',
    largeGlassShadow: '0px 4px 16px rgba(0, 0, 0, 0.3)',
    menuGlassShadow: '0px 18px 48px rgba(0, 0, 0, 0.45)',
    macMenuGlassShadow: '0px 8px 24px rgba(0, 0, 0, 0.4)',
    // The iPad Compose frames dim the #1E1E1E content to #121212.
    scrimTouch: 'rgba(0, 0, 0, 0.4)',
    scrimMac: 'rgba(0, 0, 0, 0.4)',
    menuShadow: '0px 18px 48px rgba(0, 0, 0, 0.45)',
    cardShadow: '0px 25.3px 80.5px rgba(0, 0, 0, 0.22)',
    // Above the top edge of the Mac composer docked over the reader.
    dockShadow: '0px -2px 5px rgba(0, 0, 0, 0.08)',
    toastShadow: '0px 18px 48px rgba(0, 0, 0, 0.45)',
    macPaletteShadow: '0px 6px 16px rgba(0, 0, 0, 0.3)',
    ipadPaletteShadow: '0px 6px 24px rgba(0, 0, 0, 0.12)',
    iphonePaletteShadow: '0px 10px 30px rgba(0, 0, 0, 0.18)',
    sheetGlassShade: 'rgba(0, 0, 0, 0)',
  },
};

// A Mail Profile's Color fills its monogram behind white; Graphite is the brand monogram.
export const profilePalette = {
  light: {
    graphite: palette.light.brandMonogram,
    blue: '#0A58CA',
    indigo: '#3634A3',
    purple: '#8944AB',
    pink: '#C2185B',
    teal: '#0E7490',
    green: '#237A3A',
    brown: '#7A5C3E',
  },
  dark: {
    graphite: palette.dark.brandMonogram,
    blue: '#3B6FD6',
    indigo: '#5E5CE6',
    purple: '#9558BB',
    pink: '#D6336C',
    teal: '#117C97',
    green: '#2A8443',
    brown: '#8C6A4A',
  },
};

// A Mailbox Connection's display Color marks its row and its unread dots in the system colors the
// frames draw; `none` rings a connection without one.
export const connectionPalette = {
  light: {
    none: '#AEAEB2',
    graphite: '#8E8E93',
    blue: '#007AFF',
    indigo: '#5856D6',
    purple: '#AF52DE',
    pink: '#FF2D55',
    teal: '#30B0C7',
    green: '#34C759',
    brown: '#A2845E',
  },
  dark: {
    none: '#636366',
    graphite: '#8E8E93',
    blue: '#0A84FF',
    indigo: '#5E5CE6',
    purple: '#BF5AF2',
    pink: '#FF375F',
    teal: '#40C8E0',
    green: '#30D158',
    brown: '#AC8E68',
  },
};

const style = (
  fontSize: number,
  lineHeight: number,
  fontWeight: '400' | '500' | '600' | '700',
) => ({ fontSize, lineHeight, fontWeight });

export const typography = {
  macos: {
    largeTitle: style(26, 32, '400'),
    title2: style(17, 22, '400'),
    title3: style(15, 20, '400'),
    title3Emphasized: style(15, 20, '600'),
    body: style(13, 16, '400'),
    bodyEmphasized: style(13, 16, '600'),
    subheadline: style(11, 14, '400'),
    subheadlineEmphasized: style(11, 14, '600'),
    caption1Emphasized: style(10, 13, '500'),
  },
  ios: {
    largeTitle: style(34, 41, '700'),
    headline: style(17, 22, '600'),
    body: style(17, 22, '400'),
    subheadline: style(15, 20, '400'),
    subheadlineEmphasized: style(15, 20, '600'),
    footnote: style(13, 18, '400'),
    caption1: style(12, 16, '400'),
    caption1Emphasized: style(12, 16, '600'),
    title3Emphasized: style(20, 25, '600'),
  },
  ipadList: {
    // The Bulk Selection frames' reading pane count (#3547).
    title2: style(20, 25, '400'),
    title3Emphasized: style(17, 23, '600'),
    body: style(15, 18, '400'),
    subheadline: style(13, 16, '400'),
  },
  reading: {
    subject: style(20, 25, '700'),
    body: style(15, 22, '400'),
  },
};

// The 8-bit sRGB channels of a `#RRGGBB` color.
export const channelsOf = (color: string) =>
  [1, 3, 5].map((at) => Number.parseInt(color.slice(at, at + 2), 16));

// WCAG relative luminance of 8-bit sRGB channels.
export const luminanceOf = (channels: readonly number[]) => {
  const [red = 0, green = 0, blue = 0] = channels.map((channel) => {
    const value = channel / 255;
    return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
  });
  return 0.2126 * red + 0.7152 * green + 0.0722 * blue;
};

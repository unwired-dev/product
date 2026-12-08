import type { SplitDisplayMode } from 'react-native-screens/experimental';

import { Host, RNHostView, Button as SwiftUIButton } from '@expo/ui/swift-ui';
import {
  buttonStyle,
  accessibilityLabel as spokenLabel,
} from '@expo/ui/swift-ui/modifiers';
import { ipadListScale } from '@private-email/mail-core/theme';
import { createContext, use, useMemo, useState } from 'react';
import { Platform, StyleSheet, View } from 'react-native';

import { SFSymbol } from './design.tsx';
import { useLocalization } from './localization.ts';
import { usePalette } from './theme.ts';

// The touch target reaches 6pt past the frame's toolbar-button box, which keeps its place.
const slop = 6;

const styles = StyleSheet.create({
  host: { margin: -slop },
  toggle: {
    width: 32 * ipadListScale + 2 * slop,
    height: 28 * ipadListScale + 2 * slop,
    alignItems: 'center',
    justifyContent: 'center',
  },
});

// Beside the list, the window's sidebar toggle: whether Mailboxes shows, and the way to change it.
// Without it, as when the split view collapses, UIKit's navigation bars carry the way back.
// At the accessibility text sizes, `showList` brings the list back where Mailboxes takes its place,
// for the list's own commands, search and filter (#2193).
export const SidebarToggleContext = createContext<
  | Readonly<{ shown: boolean; toggle: () => void; showList?: () => void }>
  | undefined
>(undefined);

// The sidebar toggle, at the trailing end of the sidebar's top row while it shows, or beside the
// list's command input while it hides: the system button, with the symbol as its label (#3143).
export function SidebarToggle() {
  const sidebar = use(SidebarToggleContext);
  const colors = usePalette();
  const { t } = useLocalization();
  if (sidebar === undefined) {
    return null;
  }
  return (
    <Host
      matchContents
      style={styles.host}>
      <SwiftUIButton
        onPress={() => {
          sidebar.toggle();
        }}
        modifiers={[
          buttonStyle('plain'),
          spokenLabel(
            t(sidebar.shown ? 'native.hideSidebar' : 'native.showSidebar'),
          ),
        ]}>
        <RNHostView matchContents>
          <View
            accessibilityElementsHidden
            style={styles.toggle}>
            <SFSymbol
              name="sidebar.leading"
              color={colors.textPrimary}
            />
          </View>
        </RNHostView>
      </SwiftUIButton>
    </Host>
  );
}

// The display mode the iPad frames draw for the orientation, where UIKit's automatic one differs,
// once UIKit has placed the side-by-side columns and until the person chooses one.
function framedMode(
  displayMode: SplitDisplayMode,
  placedSideBySide: boolean,
  portrait: boolean,
): SplitDisplayMode | undefined {
  if (displayMode !== 'automatic' || !placedSideBySide) {
    return undefined;
  }
  if (portrait) {
    return 'oneBesideSecondary';
  }
  return Platform.OS === 'ios' && Platform.isPad
    ? 'twoBesideSecondary'
    : undefined;
}

// Side by side, the columns draw their own headers, so the sidebar's toggle is ours: it asks UIKit
// for the display mode with or without Mailboxes beside the list, and follows each change UIKit
// makes, such as on rotation.
// Only a split view showing its columns side by side has the toggle.
// At the accessibility text sizes three columns break words between characters, so Mailboxes
// hides in either orientation and the toggle shows it in the list's place, beside the reader
// (#2193).
export function useSidebarToggle(
  sideBySide: boolean,
  portrait: boolean,
  largeText = false,
) {
  const [displayMode, setDisplayMode] = useState<SplitDisplayMode>('automatic');
  const [shown, setShown] = useState(true);
  const [listed, setListed] = useState(false);
  // UIKit ignores a display mode requested before it first places the columns, so the Portrait
  // one waits for its first report.
  const [placed, setPlaced] = useState(false);
  // A rotation returns to the new orientation's default, even after Show or Hide Sidebar (#2414).
  const [orientation, setOrientation] = useState(portrait);
  if (orientation !== portrait) {
    setOrientation(portrait);
    setDisplayMode('automatic');
    setListed(false);
  }
  const inList = largeText && sideBySide && listed;
  const value = useMemo(
    () =>
      largeText
        ? {
            shown: inList,
            toggle: () => {
              setListed(!inList);
            },
            showList: () => {
              setListed(false);
            },
          }
        : {
            shown,
            toggle: () => {
              setDisplayMode(
                shown ? 'oneBesideSecondary' : 'twoBesideSecondary',
              );
            },
          },
    [largeText, inList, shown],
  );
  // The iPad frames choose the columns for each orientation: Portrait hides Mailboxes and keeps
  // the list beside the reader, where UIKit would show all three columns; Landscape shows all
  // three, which UIKit's automatic mode leaves out at a launch in Landscape (#3515).
  const orientationDefault = framedMode(
    displayMode,
    sideBySide && placed,
    portrait,
  );
  return {
    value: sideBySide ? value : undefined,
    // The Mailboxes column's, which at the accessibility text sizes stays hidden.
    column: sideBySide && !largeText ? value : undefined,
    // Mailboxes shows in the list's column, in its place.
    inList,
    hideInList: () => {
      setListed(false);
    },
    displayMode:
      largeText && sideBySide && placed
        ? 'oneBesideSecondary'
        : (orientationDefault ?? displayMode),
    follow: (next: string) => {
      setPlaced(true);
      setShown(next.startsWith('two'));
      // Once the person has chosen a mode, by the toggle or by a swipe that leaves the
      // orientation's default, record the one UIKit reports, so the next toggle always asks for a
      // change; until then the orientation chooses. The largest text sizes' hidden Mailboxes are
      // not a choice, so returning from them keeps the one made before.
      if (
        !largeText &&
        (next === 'oneBesideSecondary' || next === 'twoBesideSecondary')
      ) {
        setDisplayMode((mode) =>
          mode === 'automatic' &&
          (orientationDefault === undefined || next === orientationDefault)
            ? mode
            : next,
        );
      }
    },
  };
}

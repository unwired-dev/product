import type { StyleProp, TextStyle, ViewStyle } from 'react-native';

import { Host, RNHostView, Button as SwiftUIButton } from '@expo/ui/swift-ui';
import {
  buttonStyle,
  contentShape,
  disabled as inactive,
  shapes,
  accessibilityLabel as spokenLabel,
  accessibilityValue as spokenValue,
} from '@expo/ui/swift-ui/modifiers';
import { StyleSheet, Text, View } from 'react-native';

import { useLocalization } from './localization.ts';
import { textStyles, usePalette } from './theme.ts';

const styles = StyleSheet.create({
  target: {
    flexGrow: 1,
    minHeight: 44,
    minWidth: 44,
    justifyContent: 'center',
    alignItems: 'flex-start',
    paddingVertical: 4,
  },
  composer: { paddingHorizontal: 8 },
  hidden: { opacity: 0 },
});

// A text button, the system button with its text as the label (#3269). Disabled greys; composer
// actions are padded controls at the body size of its fields. React Native lays the text out, and
// the button, drawn over it, takes its place and size: a new width or text size resizes both. The
// system dims a disabled button's label below the frames' grey, so then the text beneath shows.
export function Action({
  label,
  accessibilityLabel,
  onPress,
  disabled = false,
  destructive = false,
  expanded,
  variant = 'reader',
  textStyle,
  targetStyle,
}: {
  readonly label: string;
  readonly accessibilityLabel?: string;
  readonly onPress: () => void;
  readonly disabled?: boolean;
  readonly destructive?: boolean;
  readonly expanded?: boolean;
  readonly variant?: 'reader' | 'composer';
  // Replaces the label's type, such as the composer's Show Quoted Text.
  readonly textStyle?: StyleProp<TextStyle>;
  // Lays the label out within its target, such as the reader's Show Quoted Text.
  readonly targetStyle?: StyleProp<ViewStyle>;
}) {
  const colors = usePalette();
  const { t } = useLocalization();
  let color = destructive ? colors.statusDestructive : colors.accentInk;
  if (disabled) {
    color = colors.textSecondary;
  }
  const composer = variant === 'composer';
  const text = (
    <Text
      style={[
        composer ? textStyles.body : textStyles.subheadline,
        textStyle,
        { color },
      ]}>
      {label}
    </Text>
  );
  const target = [styles.target, composer && styles.composer, targetStyle];
  return (
    // SwiftUI runs the press, outside React Native's responder system. This claims the touch as the
    // responder, so a scroll view with `handled` taps keeps the keyboard up.
    <View onStartShouldSetResponder={() => !disabled}>
      <View
        accessibilityElementsHidden
        style={[target, !disabled && styles.hidden]}>
        {text}
      </View>
      <Host
        ignoreSafeArea="all"
        style={StyleSheet.absoluteFill}>
        <SwiftUIButton
          onPress={onPress}
          modifiers={[
            buttonStyle('plain'),
            contentShape(shapes.rectangle()),
            inactive(disabled),
            spokenLabel(accessibilityLabel ?? label),
            ...(expanded === undefined
              ? []
              : [
                  spokenValue(
                    t(`common.${expanded ? 'expanded' : 'collapsed'}`),
                  ),
                ]),
          ]}>
          <RNHostView>
            <View
              accessibilityElementsHidden
              style={[target, disabled && styles.hidden]}>
              {text}
            </View>
          </RNHostView>
        </SwiftUIButton>
      </Host>
    </View>
  );
}

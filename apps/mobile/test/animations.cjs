const { TextDecoder } = require('node:util');
const { configure } = require('@testing-library/react-native');
const { Animated, Modal } = require('react-native');

// Parallel Jest workers and concurrent Turbo tasks contend for CPU on CI runners, so
// give waitFor/findBy enough headroom to match jest.config.cjs's testTimeout.
configure({ asyncUtilTimeout: 5000 });

// The preset installs Expo's UTF-8-only decoder beside Node's Buffer, a pairing no device has;
// @exodus/bytes then trusts it as native and fails to load. Packaged builds verify device decoding.
globalThis.TextDecoder = TextDecoder;

// The preset's native Modal substitute omits iOS's dismissal-completion event.
Modal.prototype.componentDidUpdate = function (previous) {
  if (previous.visible === true && this.props.visible === false) {
    this.props.onDismiss?.();
  }
};

// Without a native stack, a stack screen appears once it mounts.
jest.mock('react-native-screens', () => {
  const React = require('react');
  const { Pressable } = require('react-native');
  const screens = jest.requireActual('react-native-screens');
  function ScreenStack({ children, ...props }) {
    const pages = React.Children.toArray(children).filter(React.isValidElement);
    return React.createElement(
      screens.ScreenStack,
      props,
      pages.map((page, index) =>
        React.cloneElement(page, { headerActive: index === pages.length - 1 }),
      ),
    );
  }
  function ScreenStackItem({
    onAppear,
    headerActive = true,
    headerConfig,
    children,
    ...props
  }) {
    const appear = React.useRef(onAppear);
    React.useEffect(() => {
      appear.current?.();
    }, []);
    // UIKit shows only the top screen's bar and dispatches its native item actions.
    const buttons = headerActive
      ? [
          ...(headerConfig?.headerLeftBarButtonItems ?? []),
          ...(headerConfig?.headerRightBarButtonItems ?? []),
        ]
      : [];
    return React.createElement(
      screens.ScreenStackItem,
      {
        ...props,
        headerConfig: headerActive
          ? headerConfig
          : { ...headerConfig, children: undefined },
      },
      children,
      buttons?.map((item, index) =>
        item.type === 'button'
          ? React.createElement(Pressable, {
              key: index,
              accessibilityRole: 'button',
              accessibilityLabel: item.accessibilityLabel ?? item.title,
              accessibilityState: { disabled: item.disabled === true },
              disabled: item.disabled,
              onPress: item.onPress,
            })
          : null,
      ),
    );
  }
  return { ...screens, ScreenStack, ScreenStackItem };
});

// Without SwiftUI, presenters retain hidden content like the installed Expo views. The system's
// accessibility escape dismisses them; a sheet finishes dismissing at once.
jest.mock('@expo/ui/swift-ui', () => {
  const React = require('react');
  const { Pressable, Text, View } = require('react-native');
  function Passthrough({ children }) {
    return React.createElement(React.Fragment, null, children);
  }
  function Presented({ testID, shown = true, onIsPresentedChange, children }) {
    return React.createElement(
      View,
      {
        testID,
        style: shown ? undefined : { display: 'none' },
        onAccessibilityEscape: () => {
          onIsPresentedChange?.(false);
        },
      },
      children,
    );
  }
  function BottomSheet({
    isPresented,
    onIsPresentedChange,
    onDismiss,
    children,
  }) {
    const [shown, setShown] = React.useState(isPresented);
    const [mounted, setMounted] = React.useState(isPresented);
    if (isPresented && !mounted) {
      setMounted(true);
    }
    if (isPresented && !shown) {
      setShown(true);
    }
    React.useEffect(() => {
      if (shown && !isPresented) {
        setShown(false);
        onDismiss?.();
      }
    }, [shown, isPresented, onDismiss]);
    return mounted
      ? React.createElement(
          Presented,
          { testID: 'bottom-sheet', shown, onIsPresentedChange },
          children,
        )
      : null;
  }
  // An alert shows its title, message and actions while presented. Like the native view, it keeps
  // its own presentation, which follows the prop's changes, and reports the system's dismissal.
  function Alert({
    testID,
    title,
    isPresented,
    onIsPresentedChange,
    children,
  }) {
    const [requested, setRequested] = React.useState(isPresented);
    const [shown, setShown] = React.useState(isPresented);
    if (requested !== isPresented) {
      setRequested(isPresented);
      setShown(isPresented);
    }
    return shown
      ? React.createElement(
          View,
          {
            testID,
            accessibilityViewIsModal: true,
            onAccessibilityEscape: () => {
              setShown(false);
              onIsPresentedChange?.(false);
            },
          },
          React.createElement(Text, { accessibilityRole: 'header' }, title),
          children,
        )
      : null;
  }
  Alert.Trigger = Passthrough;
  Alert.Actions = Passthrough;
  Alert.Message = Passthrough;
  // Form controls render their text, and a button its pressable label, for component journeys.
  function Section({ title, header, footer, children }) {
    return React.createElement(
      React.Fragment,
      null,
      title === undefined ? header : React.createElement(Text, null, title),
      children,
      footer,
    );
  }
  function Labeled({ label, title, children }) {
    return React.createElement(
      React.Fragment,
      null,
      typeof (label ?? title) === 'string'
        ? React.createElement(Text, null, label ?? title)
        : label,
      children,
    );
  }
  function Button({ label, onPress, modifiers, children }) {
    return React.createElement(
      Pressable,
      {
        // The link trait reads a button as a link.
        accessibilityRole: modifiers?.some(
          (each) =>
            each.$type === 'accessibilityAddTraits' &&
            each.traits.includes('isLink'),
        )
          ? 'link'
          : 'button',
        accessibilityLabel: modifiers?.find(
          (each) => each.$type === 'accessibilityLabel',
        )?.label,
        accessibilityHint: modifiers?.find(
          (each) => each.$type === 'accessibilityHint',
        )?.hint,
        accessibilityValue: (() => {
          const value = modifiers?.find(
            (each) => each.$type === 'accessibilityValue',
          )?.value;
          return value === undefined ? undefined : { text: value };
        })(),
        accessibilityState: modifiers?.some(
          (each) =>
            each.$type === 'accessibilityAddTraits' &&
            each.traits.includes('isSelected'),
        )
          ? { selected: true }
          : undefined,
        onPress,
        disabled: modifiers?.some(
          (each) => each.$type === 'disabled' && each.disabled,
        ),
      },
      label === undefined ? children : React.createElement(Text, null, label),
    );
  }
  // A context menu shows its items once its trigger is long-pressed, and closes when one is chosen.
  function ContextMenu({ children }) {
    const [open, setOpen] = React.useState(false);
    const parts = React.Children.toArray(children);
    const items = parts.find((child) => child.type === ContextMenu.Items);
    return React.createElement(
      View,
      {
        accessibilityActions: [{ name: 'longpress' }],
        onAccessibilityAction: ({ nativeEvent }) => {
          if (nativeEvent.actionName === 'longpress') {
            setOpen(true);
          }
        },
      },
      parts.find((child) => child.type === ContextMenu.Trigger),
      open
        ? React.Children.map(items?.props.children, (item) =>
            item?.props.onPress === undefined
              ? item
              : React.cloneElement(item, {
                  onPress: () => {
                    setOpen(false);
                    item.props.onPress();
                  },
                }),
          )
        : null,
    );
  }
  ContextMenu.Trigger = function Trigger({ children }) {
    return React.createElement(React.Fragment, null, children);
  };
  ContextMenu.Items = function Items({ children }) {
    return React.createElement(React.Fragment, null, children);
  };
  // A menu picker lists its options as radios; each option's tag modifier is its value.
  function Picker({
    label,
    selection,
    onSelectionChange,
    modifiers,
    children,
  }) {
    const disabled = modifiers?.some(
      (modifier) => modifier.$type === 'disabled' && modifier.disabled,
    );
    return React.createElement(
      View,
      { accessibilityLabel: label, accessibilityRole: 'radiogroup' },
      React.Children.map(children, (option) => {
        const value = option.props.modifiers.find(
          (modifier) => modifier.$type === 'tag',
        ).tag;
        return React.createElement(
          Pressable,
          {
            accessibilityRole: 'radio',
            accessibilityState: { checked: value === selection, disabled },
            disabled,
            onPress: () => {
              onSelectionChange?.(value);
            },
          },
          React.createElement(Text, null, option.props.children),
        );
      }),
    );
  }
  // A date picker shows its selection as an adjustable value; `dateChange` picks another.
  function DatePicker({ title, selection, onDateChange }) {
    return React.createElement(View, {
      accessible: true,
      accessibilityRole: 'adjustable',
      accessibilityLabel: title,
      accessibilityValue: { text: selection?.toISOString() },
      onDateChange,
    });
  }
  // A popover keeps its trigger in place and presents its content beside it.
  function Popover({ isPresented, onIsPresentedChange, children }) {
    return React.Children.map(children, (child) => {
      if (child.type !== Popover.Content) {
        return child;
      }
      return React.createElement(
        Presented,
        { testID: 'popover', shown: isPresented, onIsPresentedChange },
        child,
      );
    });
  }
  // A distinct component, so Popover can tell its content from its trigger.
  function Content({ children }) {
    return React.createElement(React.Fragment, null, children);
  }
  Popover.Trigger = Passthrough;
  Popover.Content = Content;
  // Substitute only the native appearance event; it is separate from RN layout.
  function Group({ modifiers, children }) {
    return React.createElement(
      View,
      {
        onAppear: () => {
          for (const modifier of modifiers ?? []) {
            if (modifier.$type === 'onAppear') {
              modifier.eventListener({});
            }
          }
        },
      },
      children,
    );
  }
  // A list row offers the system's Delete, as its swipe and edit mode do, and a move by one place
  // within its group, as edit mode's drag handle does.
  function List({ children }) {
    return React.createElement(React.Fragment, null, children);
  }
  List.ForEach = function ForEach({
    data,
    keyExtractor,
    onDelete,
    onMove,
    children,
  }) {
    return data.map((item, index) =>
      React.createElement(
        View,
        {
          key: keyExtractor(item, index),
          testID: 'list-row',
          accessibilityActions: [
            ...(onDelete === undefined ? [] : [{ name: 'delete' }]),
            ...(onMove === undefined
              ? []
              : [{ name: 'moveUp' }, { name: 'moveDown' }]),
          ],
          onAccessibilityAction: ({ nativeEvent }) => {
            if (nativeEvent.actionName === 'delete') {
              onDelete([index]);
            } else if (nativeEvent.actionName === 'moveUp') {
              onMove([index], index - 1);
            } else if (nativeEvent.actionName === 'moveDown') {
              onMove([index], index + 2);
            }
          },
        },
        children({ item, index }),
      ),
    );
  };
  return {
    Alert,
    BottomSheet,
    Button,
    ContextMenu,
    DatePicker,
    Divider: () => null,
    Form: Passthrough,
    Popover,
    Group,
    Host: Passthrough,
    HStack: Passthrough,
    Image: () => null,
    Label: Labeled,
    LabeledContent: Labeled,
    List,
    Picker,
    ProgressView: () => null,
    RNHostView: Passthrough,
    Section,
    Spacer: () => null,
    Text,
    VStack: Passthrough,
  };
});
jest.mock('@expo/ui/swift-ui/modifiers', () => ({
  accessibilityAddTraits: (traits) => ({
    $type: 'accessibilityAddTraits',
    traits,
  }),
  accessibilityIdentifier: (identifier) => ({
    $type: 'accessibilityIdentifier',
    identifier,
  }),
  accessibilityLabel: (label) => ({ $type: 'accessibilityLabel', label }),
  accessibilityElement: (children) => ({
    $type: 'accessibilityElement',
    children,
  }),
  imageScale: (scale) => ({ $type: 'imageScale', scale }),
  alignmentGuide: (guide, value) => ({ $type: 'alignmentGuide', guide, value }),
  accessibilityHidden: (hidden = true) => ({
    $type: 'accessibilityHidden',
    hidden,
  }),
  accessibilityRemoveTraits: (traits) => ({
    $type: 'accessibilityRemoveTraits',
    traits,
  }),
  accessibilityHint: (hint) => ({ $type: 'accessibilityHint', hint }),
  accessibilityValue: (value) => ({ $type: 'accessibilityValue', value }),
  background: (style, shape) => ({ $type: 'background', style, shape }),
  buttonBorderShape: (shape) => ({ $type: 'buttonBorderShape', shape }),
  buttonStyle: (style) => ({ $type: 'buttonStyle', style }),
  contentShape: (shape) => ({ $type: 'contentShape', shape }),
  controlSize: (size) => ({ $type: 'controlSize', size }),
  createModifier: (type, params) => ({ $type: type, ...params }),
  datePickerStyle: (style) => ({ $type: 'datePickerStyle', style }),
  labelStyle: (style) => ({ $type: 'labelStyle', style }),
  labelsHidden: () => ({ $type: 'labelsHidden' }),
  disabled: (disabled) => ({ $type: 'disabled', disabled }),
  opacity: (value) => ({ $type: 'opacity', value }),
  environment: (key, value) => ({ $type: 'environment', key, value }),
  fixedSize: (params) => ({ $type: 'fixedSize', ...params }),
  font: (params) => ({ $type: 'font', ...params }),
  foregroundStyle: (style) => ({ $type: 'foregroundStyle', style }),
  frame: (params) => ({ $type: 'frame', ...params }),
  glassEffect: (params) => ({ $type: 'glassEffect', ...params }),
  ignoreSafeArea: (params) => ({ $type: 'ignoreSafeArea', ...params }),
  kerning: (value) => ({ $type: 'kerning', value }),
  lineLimit: (limit) => ({ $type: 'lineLimit', limit }),
  listRowBackground: (color) => ({ $type: 'listRowBackground', color }),
  listRowInsets: (params) => ({ $type: 'listRowInsets', ...params }),
  listSectionMargins: (params) => ({ $type: 'listSectionMargins', ...params }),
  listSectionSpacing: (spacing) => ({ $type: 'listSectionSpacing', spacing }),
  listStyle: (style) => ({ $type: 'listStyle', style }),
  minimumScaleFactor: (factor) => ({ $type: 'minimumScaleFactor', factor }),
  monospacedDigit: () => ({ $type: 'monospacedDigit' }),
  onAppear: (eventListener) => ({ $type: 'onAppear', eventListener }),
  padding: (params) => ({ $type: 'padding', ...params }),
  pickerStyle: (style) => ({ $type: 'pickerStyle', style }),
  scrollContentBackground: (visible) => ({
    $type: 'scrollContentBackground',
    visible,
  }),
  shapes: {
    capsule: () => ({ type: 'capsule' }),
    circle: () => ({ type: 'circle' }),
    rectangle: () => ({ type: 'rectangle' }),
    roundedRectangle: (params) => ({ type: 'roundedRectangle', ...params }),
  },
  tag: (tag) => ({ $type: 'tag', tag }),
  tint: (tint) => ({ $type: 'tint', tint }),
  underline: (params) => ({ $type: 'underline', ...params }),
  presentationBackground: (style) => ({
    $type: 'presentationBackground',
    style,
  }),
  presentationDetents: (detents) => ({ $type: 'presentationDetents', detents }),
  presentationDragIndicator: (visibility) => ({
    $type: 'presentationDragIndicator',
    visibility,
  }),
  presentationSizing: (sizing) => ({ $type: 'presentationSizing', sizing }),
}));

// Component journeys substitute the native animation driver with its completed frame.
// Native journeys remain responsible for motion timing and appearance.
beforeEach(() => {
  jest.spyOn(Animated, 'timing').mockImplementation((value, { toValue }) => ({
    start: (complete) => {
      value.setValue(toValue);
      complete?.({ finished: true });
    },
    stop: () => undefined,
    reset: () => undefined,
  }));
});

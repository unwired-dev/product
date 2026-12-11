import type { ComponentProps, Ref } from 'react';

import { useImperativeHandle } from 'react';
import { View } from 'react-native';

// Scripts the host ran in its page, in order.
export const injectedScripts: string[] = [];
// How often the host made the view its window's first responder.
export const focusRequests = { count: 0 };

// The isolated WebKit view at the Jest native boundary. Tests read its configuration and drive
// its native events: content size, navigation requests and content-process termination.
export function WebView({
  ref,
  ...props
}: ComponentProps<typeof View> & {
  readonly ref?: Ref<{
    injectJavaScript: (script: string) => void;
    requestFocus: () => void;
  }>;
}) {
  useImperativeHandle(ref, () => ({
    injectJavaScript: (script) => {
      injectedScripts.push(script);
    },
    requestFocus: () => {
      focusRequests.count += 1;
    },
  }));
  return (
    <View
      testID="message-webview"
      {...props}
    />
  );
}

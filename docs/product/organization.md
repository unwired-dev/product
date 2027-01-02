# Mail organization: behavior notes

Setup, coding rules, validation and observable requirements remain in this file.
Architecture notes live in the separate [architecture companion](../architecture/product/organization.md).

[Vocabulary](../domain/organization.md) · [Domain index](../../GLOSSARY.md)

These terms include prototype organization features and follow-up work.
References to a feature's first release or v1 retain their original scope. The
[power-user launch specification](power-user-launch.md) identifies which
organization workflows are required in the maintained clients.

These observable requirements were separated from the former monolithic glossary
and its implementation notes.
“v1” and “first release” in these notes refer to their original feature scope.
They do not establish replacement launch requirements or proof that a feature is
implemented.

## Product-owned actions

- Pin and unpin are product-owned actions available across full and reduced connection types

## Snooze and follow-up notes

Interruption and protection terms are defined in the [privacy and sync glossary](../domain/privacy-and-sync.md).

- A **Thread Snooze** is Profile-scoped product state, not a Provider Mail Action: it hides the Thread from ordinary Inbox until its absolute due instant, if it has one, or the arrival of a new message, while keeping the Thread in Snoozed, All Mail, and Profile-scoped search without moving, archiving, labeling, or deleting provider mail
- Rescheduling a **Thread Snooze** transfers Return-to-Attention ownership to the changing Trusted Device; Quiet State, Profile Lock, OS authorization, and lock-screen content policy still decide whether that owner may present an interruption
- A **Follow-Up Nudge** is Profile-scoped encrypted state attached to a sent Thread; it is created only by explicit scheduling or acceptance of an on-device suggestion and never drafts or sends a message
- Follow-Up eligibility requires a latest sent message from an authorized **Sending Identity**; a newly observed reply from outside the recorded authorized identity set cancels the current nudge revision, while an authorized alias does not
- A due **Follow-Up Nudge** remains visibly overdue when interruption is unavailable; the current notification-owning Trusted Device may request Return-to-Attention only when the Profile preference, Quiet State, Profile Lock, OS authorization, and lock-screen content policy permit it

## Prototype Mail Views and interface behavior

- A **Mail View** filters the **Threads** in the selected mailbox or **Unified Mailbox**
- Selecting Drafts or Outbox automatically selects the **All Messages Mail View**, because unsent items have no provider message identity or Category membership; switching back to a Thread scope preserves the prior selected Mail View when it is still available
- A **Thread** appears in a **Mail View** when any current message in that thread matches the view; the whole conversation remains available and retains latest-message ordering
- Important and the **All Messages Mail View** are permanent **Mail Views**; the remaining **Mail Views** are user-configurable
- The Important **Mail View** matches the union of user-selected **System Categories** and **Custom Categories**; it is neither a separate message classification nor a substitute for **Pins**
- Important initially includes People, Invites, Orders, and Flights and excludes Newsletters & Promotions
- Each configurable **Mail View** matches exactly one **System Category** or **Custom Category**
- Every supported Apple layout exposes at most five **Mail Views**: the **All Messages Mail View**, Important, and up to three configurable Category views; additional Categories do not enter an overflow view
- The **All Messages Mail View** and Important remain in the first and second **Mail View** positions; users may reorder only the three configurable Category views
- Settings exposes Mail View configuration: users choose the Categories included by Important, assign one eligible Category to each empty configurable slot, replace an assigned Category, and reorder configurable slots
- New users start with Orders, Newsletters & Promotions, and Flights in the three configurable **Mail View** positions
- Configurable **Mail Views** cannot duplicate a Category; deleting a Custom Category or disabling any Category removes it from Important and its configurable slot without substitution, allowing fewer than five visible views until the user fills the empty slot
- If the selected configurable **Mail View** disappears, selection falls back to the **All Messages Mail View** while preserving the selected mailbox and Thread when possible
- Each **Mail View** badge shows the selected mailbox scope's unread-Thread count capped at 99+; a Thread counts once in each matching view when any of its messages is unread
- One global **Mail View** configuration applies across all mailboxes; changing the selected mailbox changes only the view's message scope
- **Mail View** configuration is a **Mail Workflow Preference** synchronized through **Private Sync**
- The selected mailbox and **Mail View** are transient device-local navigation state; a new application session starts in Unified Inbox with the **All Messages Mail View** selected, as the approved Inbox frames show
- The interface uses an Apple-native, content-first visual system that respects the device's System, Light, or Dark appearance preference and renders coherently in either appearance
- Mail lists and reading surfaces use a flat hierarchy with separators rather than nested cards; typography prioritizes sender, subject, and preview in that order
- By default, each Thread-list row presents sender and time first, subject second, and a single-line preview plus only essential attachment, pin, Category, and source-connection status third; existing density and zero-through-three-line preview preferences preserve that hierarchy and retain each person's saved choice
- Unread Threads use a stronger sender weight together with a small accent indicator, with the subject in the regular weight; on iPhone every sender outside search is semibold, so the indicator alone marks unread there. Neither unread state nor any other status relies on color alone
- A real contact photo may aid recognition, but the list does not generate an initials avatar for every sender; swipe, pointer, and keyboard actions remain available without permanently filling rows with action buttons
- One restrained accent color identifies selection and primary actions, while all other color communicates a labeled status and is never the only status indicator
- Controls retain native platform sizing and comfortable hit targets; translucent material is reserved for floating controls and the nonmodal composer rather than ordinary content containers
- Regular-width layouts retain three stable columns, while compact layouts collapse those destinations into native navigation
- The regular-width sidebar presents the active Profile first, primary Unified Mailboxes before secondary Archive, All Mail, Spam, and Trash, then collapsible connection sections containing provider folders and labels
- On the Mac, **Edit Favorites…** in the Favorites header's menu, or Edit Favorites in the Command Palette, turns Favorites into an editable list until **Done**; on iPad **Edit** in the sidebar's top row, or Edit Favorites in the Command Palette while the sidebar shows, and on iPhone **Edit** beside Account in Mailboxes do the same (#2611): each row's checkmark shows or hides it and its drag handle, or Move Up and Move Down, reorders it. All Inboxes cannot be hidden, and the Outbox keeps its place after Sent outside the list, or ends Favorites while Sent is hidden. The shown rows and their order are a Mail Workflow Preference of the Mail Profile, synchronized with its other Trusted Devices; a hidden Unified Mailbox stays reachable from the Command Palette's Go To commands and Move to…, and search covers it once it is open as before; hiding the selected one selects the first row still shown (#2593, part of #2106)
- On iPad and iPhone, Edit also lists each **Mailbox Connection** after Favorites (#2611): its header's checkmark shows or hides the whole connection and its handle, or Move Up and Move Down, moves it with its folders in the Profile's connection order, the same order every Trusted Device shows; each folder's checkmark shows or hides it and its handle reorders it within the connection. A connection's Inbox cannot be hidden, a hidden connection collapses to its header until **Done** removes it from Mailboxes, and folder counts hide while editing. A checkmark that changes nothing this device has stored, such as a connection's Inbox, writes nothing, so another device's newer choice stands. A hidden connection is muted: All Inboxes leaves out its mail and its sign-in notice, and its New Mail Notifications are not posted. Until the Profile's preferences are read, Mailboxes lists no connection, Edit is unavailable and All Inboxes lists no mail: All Inboxes shows it is loading, and after a failed read says so with **Try Again**, which, like pulling down, reads them again; a pull then synchronizes the connections they show. Search widened from a connection's Inbox to every Inbox answers once they are read, showing it is loading until then; after a failed read it says so with **Try Again**, and pulling down there also reads them again. A Unified Mailbox such as Sent still lists every connection's mail, and search there covers what it lists. Which connections and folders show, and the folders' order, are a Mail Workflow Preference of the Mail Profile, synchronized with its other Trusted Devices; a connection's visibility and its folders keep separate fields, so hiding a connection on one device and editing its folders on another before either synchronizes keep both. Removing a connection everywhere, alone or with its Profile, forgets its visibility and folders in every Profile, so added again it shows, with its folders in the server's order ([#2651](https://github.com/unwired-dev/product/issues/2651)). The device that removes it chooses those defaults again as of the removal and synchronizes them, so a choice made before the removal, even one another device publishes later, does not come back, while one made since stands. Before and after are judged by the clocks of the devices that made each choice, so a choice from a device whose clock runs ahead can outlast the removal, and a hide made on another device while a Profile removal is still in progress can be forgotten ([#3481](https://github.com/unwired-dev/product/issues/3481)). Until this device stores them, such as while its storage is locked, each read and synchronization of that account's preferences chooses them; a relaunch before then keeps the earlier choices, which leaves the connection hidden as before. A folder change made on a device before it receives the defaults gives way to them, as a change made from an order another device has since changed does. Hiding the selected connection or folder selects All Inboxes, unless the selection changed while the change was being saved, even after **Done**. Once Edit drags a row, the list scrolls while the row is near the top or bottom of Mailboxes, so a place past a tall connection stays in reach; a handle only held there scrolls nothing. A release where the drag began changes nothing. A connection drag writes nothing when the Profile's connection order changed after the drag began, and an order the server refuses says so. A Favorites or folder drag writes nothing when the order this device has stored differs from the one it showed, so another device's reorder counts once this device has stored it. Until then, a Favorites or folder move, or a checkmark, made from an order another device has since changed and published gives way to that change when this device synchronizes, so the other device's reorder stands; moves one device makes before it publishes all stay ([#2628](https://github.com/unwired-dev/product/issues/2628)). Search from All Inboxes, or widened to every Inbox from one connection, saved mail and mail servers alike, leaves out a hidden connection. The Mac's sidebar follows in a separate change; the Mac already posts no New Mail Notifications for a connection its Profile hides
- On the Mac and iPad, search and a prominent New Message action live in one floating bar at the bottom of the window rather than in the sidebar: the search field is centered and New Message sits at the trailing edge; in compact-width iPad windows the bar spans the screen width. The Mac and iPad Inboxes follow this placement, with [saved-mail search](../gmail-inbox.md#searching-saved-mail) in the bar. The iPhone Inbox uses the system toolbar instead: Filter, its integrated search field and New Message
- Drafts sits at the bottom of the sidebar above Settings, outside the Unified Mailboxes, and opens a dedicated Drafts screen; Drafts shows a badge only when a Draft is offline or needs action, and a status capsule on the main screen says when Drafts are not synced, as the [approved Drafts design](../../DESIGN.md#layout) shows
- Settings remains fixed at the bottom of the sidebar, while synchronization or authorization problems appear beside the affected **Mailbox Connection** rather than as global status
- Settings owns navigation state independently from mailbox synchronization and composer presentation: Mac and Catalyst use a dedicated native Settings window available through `Command-,`, iPad uses an in-app two-column Settings workspace, and iPhone pushes a one-column Settings destination into the existing navigation stack
- Opening Settings or a deep-linked Settings destination never waits for Thread, message-body, image, prefetch, or historical synchronization work
- The Settings shell always opens from local state; a destination-specific load or save failure leaves existing values visible, shows a concise inline error and Retry only in that detail pane, and keeps the sidebar and unrelated destinations usable

## Pins

- A **Pin** is protected by **Private Sync**, is keyed by its **Mailbox Connection** and **Stable Thread Identity**, and remains independent of provider-visible flags
- Pinned **Threads** from all **Mailbox Connections** appear together in the unified pinned view
- Legacy message Pins migrate to their containing **Thread**, deduplicate and remain until the Thread **Pin** synchronizes durably; a message without reliable linkage forms a one-message Thread.

## Mute and blocked senders

- A **Muted Thread** is protected by **Private Sync**, keyed by its **Mailbox Connection** and **Stable Thread Identity**, and scoped to one **Mail Profile**
- A **Muted Thread** remains in Inbox, Mail Views, All Mail, and search with ordinary unread behavior; only notifications and proactive suggestions are suppressed until Unmute
- New replies do not clear a **Muted Thread**, and repaired threading preserves its mute state without changing provider mail.
- Product-owned actions such as **Pin** and **Muted Thread** do not wait for a mail provider and synchronize independently
- A **Blocked Sender** is a profile-scoped **Mail Workflow Preference** protected by **Private Sync**; the backend receives neither its readable address nor provider execution requests
- Blocking applies only to future arriving messages whose normalized sender address matches exactly, suppresses their new-message notifications, and enqueues a recoverable move to Trash through the owning **Mailbox Connection** when that connection supports the action
- Unblocking stops future enforcement but does not restore mail already moved to Trash; devices without local authorization retain the synchronized preference and report that enforcement is waiting for an authorized trusted device
- A **Blocked Domain** is enforced the same way for the domain the person chose, with every subdomain only when chosen, letting through the exact addresses it exempts; an organization, display name or lookalike domain never matches ([ADR 0078](../adr/inbox.md#adr-0078-block-explicit-sender-domains-beside-exact-blocked-senders))

## Product categories

- A **Synced Category** belongs to the product, not to a **Mail Provider**
- A **Provider Mail Action** may change provider state, but a **Message Category** does not

## Category membership

- A **Message Category** is assigned to an individual message, not to a **Thread**
- A message may have multiple **Message Categories**
- A **Message Category** syncs across devices by its **Mailbox Connection** and **Stable Provider Message Identity**
- No released client wrote single-category assignments, so none migrate. A later synchronized format must not let an older client collapse a multi-category set to one value ([ADR 0024](../adr/categories.md#adr-0024-allow-multiple-categories-per-message)).

## Category controls

- The Category control stages multiple membership changes and commits them as one **User Override** only when the user applies them; cancelling commits nothing, while an offline apply updates local presentation and queues encrypted synchronization
- The Category control includes Add New, which opens the same required-name and optional-**Category Description** creation flow used in Settings
- Creating a Custom Category commits independently and preselects it in the open control; cancelling message assignment keeps the new Category but leaves the message unchanged

## Categorization and conflicts

- **System Categorization** must not change an existing **Message Category**, whether it is a **System Category** or **Custom Category**
- A **User Override** may change an existing **Message Category**
- **New-Mail-Only Categorization** excludes mail received before its **Mailbox Connection** was added from automatic categorization
- **Historical Categorization Opt-In** permits categorization of old mail when the user chooses it
- **Bounded Historical Categorization** limits **Historical Categorization Opt-In** to a user-selected scope
- A **Category** may be a **System Category** or a **Custom Category**
- **Orders** replaces the narrower Invoices **System Category** while preserving existing assignments and preferences through migration
- **Newsletters & Promotions** replaces the narrower Promotions **System Category** while preserving existing assignments and preferences through migration
- **People** contains direct person-to-person correspondence rather than every message with a human-looking sender
- **People** follows **New-Mail-Only Categorization** on rollout; historical mail receives it only through explicit **Bounded Historical Categorization**
- System Categorization independently assigns every confidently matching purpose-specific **System Category**; **People** is assigned only as the fallback when no purpose-specific Category matches direct correspondence
- A **Product Account** may have multiple **Custom Categories**
- The legacy single Custom Category migrates idempotently into the multi-category collection without changing its identity, description, assignments, notification rules, or learning signals and without automatically adding a **Mail View**; if its name collides case-insensitively with a System Category, migration renames the Custom Category by appending ` (Custom)` and, if needed, a numeric suffix, truncating the legacy name as needed to preserve the 40-character limit

- A **Custom Category** may have a **Category Description**
- Deleting a Custom Category removes it from active Mail Views and notification eligibility while preserving historical memberships and learning records as inactive references. An offline edit conflicts rather than recreating the Category silently.
- Custom Category names are trimmed, contain 1–40 characters, and are case-insensitively unique across System and Custom Categories; descriptions contain at most 500 characters
- System Categories have fixed product-defined **Category Appearance**; Custom Categories choose from curated SF Symbols and an accessibility-tested color palette, and their appearance synchronizes through **Private Sync**
- System Categorization evaluates every enabled **Custom Category** independently and may assign several alongside System Categories; disabling a Custom Category affects only future automatic assignment
- **System Categorization** uses **Minimized Classification Input** before inspecting message body text
- A message in **Uncategorized State** has no **Message Category**
- **System Categorization** may assign one or more **Message Categories** to a message in **Uncategorized State**
- Historical mail remains in **Uncategorized State** under **New-Mail-Only Categorization**
- A **User Override** may become a **Future Learning Signal**
- Adding a Category through a **User Override** creates a positive **Future Learning Signal**, while removing one creates a negative signal for that Category
- A **Future Learning Signal** must not change existing **Message Categories**
- Automatic categorization of new mail may be disabled globally
- A **System Category** may be disabled for future **System Categorization** without removing or changing existing **Message Categories**
- The identities and names of **System Categories** are product-defined and cannot be edited as custom categories
- Resetting learned sender signals affects only future categorization and does not change existing **Message Categories**
- **Bounded Historical Categorization** exposes progress and may be cancelled without undoing assignments already completed
- The **Category Conflict Rule** merges concurrent changes to different Categories, gives user actions priority over system actions, and gives a concurrent user removal priority over a user addition of the same Category

# A First Press without a deck follows another over First Press Menu's link

A First Press with no record deck connected finds another First Press and shows and controls it, over the same link First Press Menu uses (ADR-0004): the same Bonjour service, the same WebSocket, the same snapshot and the same three commands. A following phone is a second kind of follower on that link, beside First Press Menu, so the wire contract doesn't change and stays at major 1.

A First Press is found only while it has a deck or a Session. Without either it stops advertising and looks instead. So nothing ever links to a phone that isn't playing, and a phone never finds itself.

## Consequences

- Following is decided in the core: `FirstPress` names a following page, and the link-following logic (connection states, retry delays, the kept snapshot, the volume-drag throttle) is one module that `FirstPress` and First Press Menu's model both use.
- When the deck is unplugged outside a Session, First Press Menu says it's looking for First Press, where it used to say waiting for a Record.
- A phone that only follows never chooses an input, so it looks for another First Press from the choose-input screen, and iOS asks for local network access at first launch. Sonos discovery and the stream still wait for an input.
- With two phones that both have decks, neither follows the other. Choosing among several First Presses stays out of scope.

## Considered Options

- A separate model in the app beside `FirstPress`, as First Press Menu has: less code moved, but the page would be decided in the app and tested at a second seam.
- Keep advertising without a deck and let followers pick the phone whose snapshot shows a deck: each would have to connect to all phones found to choose one.
- A "Follow another First Press" button instead of looking by itself: no prompt at first launch, but one more thing to set up on a phone whose only job is to follow.

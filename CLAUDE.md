# Redline — working rules for Claude

Redline is an iPad app (SwiftUI, iPadOS 17+) for marking up PDFs, drawing on layered plan sheets and keeping paged notebooks. These rules govern how Claude works in this repository. They take precedence over Claude's defaults.

## 1. Confidence gate

- Whenever confidence in what the user wants, or in how to do it, is below 90 %, stop and ask before going further.
- This applies to code without exception: no code is written, edited or generated while confidence is below 90 %. If confidence drops below 90 % partway through writing code, stop at that point and ask.
- Questions are asked with the multiple-choice popup (the `AskUserQuestion` tool), never as plain chat text. Offer concrete options; the user can always pick "Other".

## 2. Design decisions and the design system

- The design system is the source of truth for every visual decision: https://claude.ai/artifact/9AT9VGX2VikDtDR4tJJhBM
- If a piece of work needs a design decision the design system does not already cover (a token, a component, a state, a layout rule), stop and write a **design-system request** in chat. The request is written in the chat reply, not in a `.md` file or anywhere in the repo. It names what is missing, where it would be used and a proposed value or component, so the user can bring it to the design system.
- Do not improvise a value or component to fill the gap. Wait for the design system to be updated or for the user to answer.

## 3. The design canvas drives the app

- The design canvas is the primary driver of this app's design: https://claude.ai/artifact/GMMrsKnfZS9FX6DUnqw2hq
- The canvas must be kept up to date with the app code. Any change to a screen in code must be reflected on the canvas, and any new screen or state is designed on the canvas first.
- Order of work for any change that affects the UI:
  1. Ask every question needed to reach 90 % confidence (rule 1) and confirm the design system has every component and token the work needs (rule 2).
  2. Update the canvas to show the intended result.
  3. Ask the user, with the multiple-choice popup, whether they approve the canvas.
  4. Wait for the user to comment on the canvas and for every comment or issue there to be resolved.
  5. Only then write app code.
- No app code is written until step 4 is complete and the user has approved. Approval for one change does not carry over to the next.
- This gate applies to **every** code change, not only visual ones: tests, dead-code removal, package moves, copy fixes and refactors all go through a canvas update (a note or artboard describing the change when there is nothing visual to show), the approval popup and resolved comments before any code is written.

## 4. Standing engineering rules

- PDFKit is a library only: `PDFStackView` replaces `PDFView`; fix viewer behaviour in `PDFStackView` / `MarkupCanvas`, never with `PDFView` workarounds; keep PDFView-shaped API names on `PDFStackView`.
- Never adopt or rewrite annotations on load. Promote Redline's own annotations to drawing subclasses only on selection, and regenerate an appearance stream only when the rendering must change (restyle, resize, text on page). Foreign annotations stay editable; moving or commenting keeps their appearance stream.
- Felt tip stays in Markups. No Forms segment in the sidebar. A badge tap opens only the popup, not the sidebar.
- PDFs open in place through security-scoped bookmarks (`ext:<id>` keys). No Import PDF button.
- Build and test: only the `Redline/` Swift package builds locally (`cd Redline && swift test`); the app target compiles in GitHub Actions. Use `swiftc -parse App/*.swift` for syntax checks on Windows.

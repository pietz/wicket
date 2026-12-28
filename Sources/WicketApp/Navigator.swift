import AppKit
import Observation

/// The launcher's screens and how the user moves between them. The root's search is always at the bottom,
/// an open command over it, and the agent's screen over either (`AgentScreen`); details and the action
/// panel are layers over the screen shown. It switches screens once the next one has its content
/// (`arrive`), stages the open command's requests and hands each visit what they were answered with
/// (what a request takes and answers is the command's behavior, `CommandScreenBehavior`), routes the
/// selection the keys move and decides what Return, Escape and the arrows do. It reaches
/// the panel only through `PaletteSurface`: drawing and effects on the system, which
/// are the panel's, as are dictation (`PanelInput`) and recording a hotkey. Applying a configuration is
/// the services' (`LauncherModel`), and the agent's process, turns and permissions are `AgentSession`'s.
@MainActor @Observable
final class Navigator {
  let agent: AgentSession
  private let directory: CommandDirectory
  private let search: RootCommand
  private let store: ConfigurationStore
  private let history: UsageHistory
  /// Whether dictation is writing the input: a request made meanwhile waits for the transcript to settle,
  /// and what runs or prefills the input stops it first (`PanelInput`).
  @ObservationIgnored weak var speech: (any Speech)?
  /// The launcher's footer message, supplied by the model that owns its sources.
  @ObservationIgnored var footerProblem: () -> String? = { nil }
  var configuration: Configuration { store.configuration }
  var agentConnected: Bool { !blocksNewQuestion && store.agentConnected }
  var extensions: ExtensionHost { directory.extensions }

  init(
    agent: AgentSession, directory: CommandDirectory, root: RootCommand, store: ConfigurationStore,
    history: UsageHistory
  ) {
    self.agent = agent
    self.directory = directory
    search = root
    self.store = store
    self.history = history
    agent.onUnsent = { [weak self] question in
      guard let self else { return }
      if background?.conversation.screen.input.isEmpty == true {
        background?.conversation.screen.input = question.singleLineInput
      } else if conversing, input.isEmpty {
        input = question
      }
    }
    agent.onChange = { [weak self] in self?.agentChanged() }
    directory.extensions.onCatalogChange = { [weak self] changed in
      if changed.isEmpty { self?.commandDataChanged() } else { self?.sourcesChanged(changed) }
    }
  }

  // MARK: The screens

  /// The root's screen. The command's is in `command`, the agent's in `conversation`.
  private var base = Screen()
  private(set) var command: CommandScreen?
  var visibleCommand: CommandScreen? { conversing ? nil : command }
  private enum BackStep {
    case root(Screen, revealed: Bool)
    case command(CommandScreen, filtering: Bool)
  }
  private var backSteps: [BackStep] = []

  private func rememberScreen(filtering: Bool = false) {
    if !filtering, let id = selection { current.pick(id) }
    backSteps.append(
      command.map { .command($0, filtering: filtering) } ?? .root(base, revealed: revealedRootList))
  }

  @discardableResult private func restoreScreen() -> Bool {
    guard let step = backSteps.popLast() else { return false }
    cancelWork()
    pageTextEdit = nil
    switch step {
    case .root(let screen, let revealed):
      command = nil
      base = screen
      revealedRootList = revealed
      composedInput = input
      sizeList(now: true)
      publish()
      refresh()
    case .command(let previous, _):
      // Re-read current settings while keeping the parent’s turn for its selection and scroll.
      command = previous
      command?.begin()
      if let command {
        var request = command.request()
        request.cause = .address
        answer(command.behavior.work(for: request), for: request, typed: false, turn: previous.turn)
      }
    }
    return true
  }

  /// Escape moves the one agent screen to the launcher. Its draft and answer stay with that session.
  private var conversation: AgentScreen?
  private var background: (conversation: AgentScreen, result: Result)?
  var hasBackgroundTurn: Bool { background != nil }
  /// History keeps finished answers, but never an unsent follow-up.
  private var blocksNewQuestion: Bool {
    guard let background else { return false }
    return agent.busy || agent.problem != nil || !background.conversation.screen.input.isEmpty
  }
  private var conversing: Bool { conversation != nil }
  /// The screen shown: the agent's, the open command's, or the root's.
  private var screen: Screen {
    get { conversation?.screen ?? command?.screen ?? base }
    set {
      if conversing {
        conversation?.screen = newValue
      } else if command != nil {
        command?.screen = newValue
      } else {
        base = newValue
      }
    }
  }
  /// What is typed on the screen shown.
  var input: String {
    get { conversing ? screen.input : command?.input ?? base.input }
    set(value) {
      let newValue = value.singleLineInput
      let previous = input
      let changed = !newValue.utf8.elementsEqual(previous.utf8)
      if changed {
        finishFieldStep()
        if !conversing, arriving == nil, command?.descriptor?.restoresUnfilteredView == true {
          if case .command(_, filtering: true) = backSteps.last {
            if newValue.allSatisfy(\.isWhitespace) {
              restoreScreen()
              return
            }
          } else if previous.allSatisfy(\.isWhitespace), !newValue.allSatisfy(\.isWhitespace) {
            rememberScreen(filtering: true)
            command?.startFilter()
          }
        }
      }
      if !conversing, command != nil { command?.input = newValue } else { screen.input = newValue }
      if changed {
        pendingReturn = nil
        if command == nil, !conversing { revealedRootList = false }
        if !confirming {
          resetSelection()
          // Typing in a conversation goes back to the follow-up: Return no longer runs an item.
          if conversing { clearSelection() }
        }
      }
      if !conversing, arriving == nil {
        if agentOwnsCommandInput { return publish() }
        refresh(typed: changed)
        // The card can change as soon as the input changes, before the new rows arrive.
        if newValue.isEmpty != previous.isEmpty, search.isSearching {
          if command == nil, hasBackgroundTurn || rootNotice != nil || configuration.onboarded == false {
            sizeList()
            publish()
          } else if configuration.resultsOnlyWhenTyping {
            draw()
          }
        }
      }
    }
  }
  /// The session changed: a turn's text or status, or a permission, which needs to be seen while its
  /// screen shows. A session the navigator is ending or replacing (a reset on the way to another agent)
  /// is not: what shows next is drawn once it is there.
  private func agentChanged() {
    guard agent.active else { return }
    if let background {
      // Only a state change matters to search. Don't parse streamed Markdown or redraw on every delta.
      let activity = AgentActivity(agent)
      guard background.result.row.actions.first?.kind != .showTurn(activity) else { return }
      // A cancellation has no unseen result. The partial answer has already gone to History.
      if !agent.busy, agent.cancelledByUser { return dismissTurn() }
      self.background?.result = activity.result(for: agent)
      if activity == .ready {
        updateAfterTurn()
      } else if command == nil, input.isEmpty, overlay == nil, !inDetail {
        draw()
      }
      return
    }
    guard conversing else { return }
    if !agent.question.isEmpty { conversation?.updateAnswer(agent.page) }
    if !agent.busy, actionProblem == Self.stillAnswering { actionProblem = nil }
    let permission = agent.permissions.first
    let reviewing = openDetails.last?.permissionID
    if reviewing != permission?.id {
      permissionReturnBlocked = false
      if reviewing != nil { screen.closeDetail(over: baseTurn) }
      if let permission {
        let content = ConfirmationContent.agent(permission, name: agent.agentName, folder: agent.folder)
        openConfirmation(content, owner: .answer, permissionID: permission.id)
        if overlay != nil { return closeActions() }
      }
    }
    draw()
  }
  /// Ends the agent's screen, then its session. The caller draws the screen under it.
  private func closeConversation() {
    conversation = nil
    agent.reset()
  }

  /// The list at search and inside a command.
  private var listed: [Result] {
    if let command { return command.screen.rows }
    guard let draft = base.draftRow else { return base.rows }
    return base.rows.filter { $0.id != draft.id } + [draft]
  }
  /// The rows the list card is sized for: more show at once, fewer only after 300 ms, so a late batch
  /// such as file results does not make the panel shrink and grow again while typing. The pause counts
  /// from the first shorter list and is not restarted by later ones; once no source is pending the list
  /// is final and sized at once. A list for another screen is sized at once too: the hold is for
  /// results of one screen arriving late.
  private(set) var sizedRows = 1
  @ObservationIgnored private var shrinking: Task<Void, Never>?
  @ObservationIgnored private var sizedFor: String?
  private func sizeList(now: Bool = false) {
    let count = max(1, min(results.count, 8))
    let shown = command?.id
    let settled = search.pending.isEmpty && command?.busy != true
    guard count < sizedRows, !now, !settled, shown == sizedFor else {
      shrinking?.cancel()
      shrinking = nil
      sizedFor = shown
      sizedRows = count
      return
    }
    guard shrinking == nil else { return }
    shrinking = Task { [weak self] in
      guard (try? await Task.sleep(for: .milliseconds(300))) != nil, let self else { return }
      shrinking = nil
      sizedRows = max(1, min(results.count, 8))
      draw()
    }
  }
  /// What the arrow keys walk: the action panel's rows, the open page's targets in reading order, else
  /// the list.
  var results: [Result] {
    if let overlay { return overlay.rows }
    if let command = visibleCommand, command.visit == calendarPermissionVisit {
      return [
        Result(
          provider: command.id,
          row: Row(
            id: "waiting-for-calendar-access", title: "Waiting for Calendar Access", icon: "calendar",
            actions: []))
      ]
    }
    guard let page else {
      if conversing { return [] }
      if command == nil, input.isEmpty {
        if let background, rootResultsHeld || !composedInput.isEmpty { return homeRows + [background.result] }
        let pinned = homeRows + [background?.result, rootSetup, rootNotice].compactMap { $0 }
        // While apps answer we may still be holding the list for a typed query.
        if rootResultsHeld, !pinned.isEmpty { return pinned }
        let rows = composedInput.isEmpty ? listed : listed.filter { $0.id != OnboardingCommand.row.id }
        return pinned + rows
      }
      // Never hand Return to an empty-query suggestion while waiting for the first typed list.
      if command == nil, hasBackgroundTurn, composedInput.isEmpty { return [] }
      return listed
    }
    return page.ownedTargets.map { Result(provider: $0.owner.provider, row: $0.row) }
  }
  /// The page shown: an open detail, the conversation's answer, or the open command's body.
  var page: Page? {
    if let detail = openDetails.last { return detail.page }
    if let conversation { return conversation.answerPage }
    return command?.problem == nil ? command?.page : nil
  }
  /// Which page is shown, for the renderer (a new one starts at its top) and its keyed controls.
  var pageTurn: String { openDetails.last?.turn ?? baseTurn }
  /// The open command's items as the collection it asked for (`ProviderView.layout`), which its choice
  /// field stands above.
  private var collecting: CommandScreen? {
    guard let command = visibleCommand, overlay == nil, page == nil, command.problem == nil,
      command.shown.view.layout != nil, command.visit != calendarPermissionVisit
    else { return nil }
    return command
  }
  var collection: CollectionLayout? {
    guard let command = collecting, let layout = command.shown.view.layout else { return nil }
    let rows = command.screen.rows
    // Every key and drawing asks again. Comparing the same rows costs nothing, laying them out does.
    if let laidOut, laidOut.collection.layout == layout, laidOut.rows == rows { return laidOut.collection }
    let collection = CollectionLayout(layout, rows: rows)
    laidOut = (rows, collection)
    return collection
  }
  @ObservationIgnored private var laidOut: (rows: [Result], collection: CollectionLayout)?
  var collectionChoice: Page.Control? { collecting?.collectionChoice }
  /// The choice, while the keys are on it.
  private var selectedChoice: Page.Control? {
    selection == collecting?.choiceRow?.id ? collectionChoice : nil
  }
  /// A control of the page shown or above the collection.
  private func control(_ name: String) -> Page.Control? {
    page?.fields[name] ?? collectionChoice.flatMap { $0.name == name ? $0 : nil }
  }
  private var splits: Bool {
    guard let command = visibleCommand, overlay == nil, page == nil, command.shown.view.layout != .grid
    else { return false }
    return command.screen.rows.contains { $0.row.detail != nil || $0.row.detailBlocks != nil }
  }
  /// Split command lists show the selected item's detail, or an empty pane, without another request.
  var preview: PalettePresentation.Preview? {
    guard splits, let command else { return nil }
    let rows = command.screen.rows
    let index = rows.firstIndex { $0.id == selection }
    let row = index.map { rows[$0].row }
    let turn = "detail:\(command.id):" + (row?.id ?? "")
    let body = row?.detail ?? ""
    let page: Page
    if let blocks = row?.detailBlocks {
      page = Page(blocks: blocks, picture: row?.picture)
    } else if let parsedPreview, parsedPreview.turn == turn, parsedPreview.body == body,
      parsedPreview.page.picture == row?.picture
    {
      page = parsedPreview.page
    } else {
      page = Page(body: body, picture: row?.picture, copies: false, owner: .command(command.id))
      parsedPreview = (turn, body, page)
    }
    let pictures = index.map { [$0 + 1, $0 - 1] } ?? []
    return .init(
      page: page, turn: turn,
      nearbyPictures: pictures.compactMap { rows.indices.contains($0) ? rows[$0].row.picture : nil })
  }
  @ObservationIgnored private var parsedPreview: (turn: String, body: String, page: Page)?
  var conversationHeaderHeight: CGFloat = 32 {
    didSet { if conversationHeaderHeight != oldValue { draw() } }
  }
  /// What the last action could not do, until the next action, the user's next input or the configuration
  /// changing. Draw it with the conversation or the root, where the card may be folded.
  var actionProblem: String? {
    didSet {
      if actionProblem != oldValue, conversing || command == nil {
        draw()
      }
    }
  }

  /// Down reveals the empty root for this visit. Typing or hiding starts it over.
  private var revealedRootList = false
  /// Snapshot at open so a background update cannot replace the row under the selection.
  private var rootNotice: Result?
  private var rootSetup: Result? {
    guard input.isEmpty, configuration.onboarded == false else { return nil }
    return OnboardingCommand.invitation(shortcut: configuration.hotkey)
  }
  private var dismissedNotices: Set<String> = []
  private static let noticeProvider = "notices"
  private var rootListProblem: String?
  private var rootResultsCanBeHidden: Bool {
    configuration.resultsOnlyWhenTyping && command == nil && !conversing && overlay == nil && !inDetail
  }
  private var rootResultsHeld: Bool { rootResultsCanBeHidden && input.isEmpty && !revealedRootList }
  /// A repair or error row can be below the visible list.
  var rootResultsProblem: String? {
    rootResultsCanBeHidden ? rootListProblem : nil
  }
  var showsCard: Bool {
    !rootResultsHeld || !homeRows.isEmpty || hasBackgroundTurn || rootNotice != nil || rootSetup != nil
  }

  /// The panel the screens show in (`PaletteSurface`).
  @ObservationIgnored weak var surface: (any PaletteSurface)?
  private func draw() {
    surface?.present(.content, presentation)
    scheduleRead()
  }

  // MARK: Layers: details and the action panel

  private var baseTurn: String { conversing ? agent.turnID : command?.turn ?? "" }
  /// The details open over the page shown; those of an earlier page are not.
  private var openDetails: [Detail] { screen.details(over: baseTurn) }
  var inDetail: Bool { !openDetails.isEmpty }
  private var confirming: Bool { openDetails.last?.page.confirmation != nil }
  private func openConfirmation(
    _ content: ConfirmationContent, owner: Page.Owner, action: RowAction? = nil, origin: Result? = nil,
    permissionID: JSONValue? = nil
  ) {
    let page = Page(confirmation: content, owner: owner)
    let cancel = Result(provider: owner.provider, row: page.targets[0])
    screen.open(
      Detail(
        page: page, base: baseTurn, turn: pageTurn + ">" + UUID().uuidString,
        confirmedAction: action, origin: origin, permissionID: permissionID,
        selection: Selection(id: cancel.id, touched: true, reset: false)))
  }
  /// The selected target's id as the page knows it.
  var selectedTarget: String? {
    page == nil || overlay != nil ? selectedChoice?.id : results.first { $0.id == selection }?.row.id
  }
  /// Opens an item's content as its own page, with no model call and no extension run, and the item's
  /// own action as a row at its end. Its items may run the open command as the page it came from could.
  func openDetail(_ markdown: String, action: Row?, from result: Result?) {
    screen.open(
      Detail(
        page: Page(
          body: markdown, items: action.map { [$0] } ?? [],
          owner: conversing ? .answer : command.map { .command($0.id) } ?? .host),
        base: baseTurn,
        turn: pageTurn + ">" + (result?.row.id ?? "")))
    draw()
  }
  private var overlay: ActionPresentation?
  /// The title of the action panel; nil while it is closed.
  var actionsTitle: String? { overlay?.title }
  var actionsSource: Result? { overlay?.source }
  /// The context menu and action panel share the row's actions and the host's binding actions.
  func actions(of result: Result) -> [RowAction] {
    let preferences: [RowAction] =
      command == nil && !conversing ? directory.hosts.flatMap { $0.rootActions(for: result) } : []
    guard let target = hotkeyTarget(of: result) else { return result.row.actions + preferences }
    let bound = configuration.hotkeys.contains { $0.target == target }
    let edit: [RowAction] =
      if let list = target.entryList, let folder = target.address.extensionName {
        [
          .run(
            SettingsCommand.listAddress(folder, list, entry: target.item, keepingPrevious: true),
            title: "Edit in Settings…")
        ]
      } else { [] }
    // Returning from Settings reloads the previous screen. Offer the editor at the root and in
    // static lists, never on a program's own rendering of an item that would rerun it on return.
    let alias: [RowAction] =
      command == nil || result.row.indexedItemID != nil
      ? [SettingsCommand.aliasAction(target, current: configuration.alias(for: target))] : []
    return result.row.actions + edit + preferences + alias + [RowAction(.hotkey(target, record: true))]
      + (bound ? [RowAction(.hotkey(target, record: false))] : [])
  }
  /// The row ⌘K is about: the selected one, or on a page with nothing selected the view itself.
  private var actionSource: Result? { selectedRow ?? viewRow }
  private var selectedRow: Result? {
    results.first { $0.id == selection } ?? (selectedChoice == nil ? nil : collecting?.choiceRow)
  }
  /// The open command's page as a row: its title and the view's own actions. Nil in a detail.
  var viewRow: Result? {
    guard !conversing, let command, body != nil, !inDetail else { return nil }
    return Result(
      provider: command.id,
      row: Row(id: "detail", title: viewTitle ?? commandName ?? "Details", actions: viewActions))
  }
  /// Whether ⌘K has more to offer than Return, for the footer.
  var offersActions: Bool { overlay == nil && actionSource.map { actions(of: $0).count > 1 } == true }
  /// ⌘K: lists the actions of `source`, else of the selected row or the view, as single-action rows, so
  /// arrows, Return and clicks work as in any list. Again, it returns to where the user was.
  func toggleActions(_ source: Result? = nil) {
    if overlay != nil { return closeActions() }
    guard arriving == nil, !confirming, let source = source ?? actionSource else {
      return
    }
    let rows = actions(of: source).enumerated().map { index, action in
      Result(
        provider: "actions",
        row: Row(
          id: String(index), title: action.label, icon: action.symbol, actions: [action], tone: action.tone))
    }
    showActions(ActionPresentation(title: source.row.title, rows: rows, source: source))
  }
  private func showActions(_ panel: ActionPresentation) {
    finishPageText()
    guard let first = panel.rows.first else { return }
    overlay = panel
    focusTarget = nil
    select(first.id)
    sizeList(now: true)
    draw()
  }
  /// Back to the screen ⌘K was pressed on, with its selection as it was.
  private func closeActions() {
    guard overlay != nil else { return }
    overlay = nil
    reconcileSelection()
    sizeList(now: true)
    draw()
  }
  /// What Return or a menu item runs, and the row it came from. An action chosen in the action panel
  /// closes it and belongs to the row the panel was opened for.
  func pick(_ chosen: RowAction? = nil) -> (action: RowAction, from: Result?)? {
    guard let action = chosen ?? returnAction else { return nil }
    guard let overlay else { return (action, selected) }
    closeActions()
    return (action, overlay.source)
  }

  // MARK: Selection

  /// The selection the arrow keys move: the action panel's, the open detail's, else the screen's.
  private var current: Selection {
    get { overlay?.selection ?? screen.selection(over: baseTurn) }
    set {
      let old = current.id
      let hadDraftRow = base.draftRow != nil
      if overlay != nil {
        overlay?.selection = newValue
      } else {
        screen.select(newValue, over: baseTurn)
      }
      guard newValue.id != old else { return }
      // The draft is gone, so the input takes the keys again.
      if command == nil { focusTarget = nil }
      if hadDraftRow, base.draftRow == nil {
        sizeList()
        return draw()
      }
      surface?.present(.selection, presentation)
    }
  }
  var selection: String? { current.id }
  func select(_ id: String?) {
    pendingReturn = nil
    let repicked = id == current.id && (!current.picked || permissionReturnBlocked)
    permissionReturnBlocked = false
    current.pick(id)
    // Same row, so the setter draws nothing, but Return may now act on it: the footer shows its hint.
    if repicked { surface?.present(.selection, presentation) }
  }
  private func clearSelection() {
    current.touched = false
    current.id = nil
  }
  private func resetSelection() { screen.startSelectionOver(over: baseTurn) }
  /// The one step after a screen's content changed: the selection follows it, then the panel draws it.
  private func publish(resizing: Bool = false) {
    if resizing { sizeList() }
    retainSelection()
    draw()
  }
  private func retainSelection() {
    guard overlay == nil else { return }
    var selection = current
    // The choice is above the rows, not one of them, and keeps the keys while it changes them.
    if selectedChoice != nil, !selection.reset { return }
    let opensWithPreview = splits && input.isEmpty
    selection.follow(
      results.map(\.id), waits: itemsWait && !opensWithPreview, onPage: page != nil,
      pending: !search.pending.isEmpty)
    current = selection
  }
  /// Back on a screen or page as the user left it: its own selection, kept unless its rows changed meanwhile.
  private func reconcileSelection() {
    current.reset = false
    retainSelection()
  }
  /// Whether the input has the first say, so items wait for an arrow key and typing leaves them: in a
  /// conversation Return sends the follow-up, in a submit command it sends the request, and on a page
  /// it runs the view's actions. Wicket's permission gate for what is typed and filled in now is the
  /// exception: sending that request again would only show the gate again, so Return opens Settings.
  private var itemsWait: Bool {
    overlay == nil && !confirming && (conversing || agentOwnsCommandInput || submits || page != nil)
      && !gateIsCurrent
  }
  private var gateIsCurrent: Bool {
    guard let command, !conversing, command.showsPermissionGate else { return false }
    return !agentOwnsCommandInput || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  /// Shows the held-back results, as ↓ does: recording a shortcut draws its prompt in the selected row.
  func revealRootResults() {
    guard rootResultsHeld else { return }
    revealedRootList = true
    sizeList(now: true)
    draw()
  }
  /// Arrow keys: the first press enters the items under the input, and up from the first leaves them.
  func move(_ delta: Int) {
    finishPageText()
    if delta > 0 { revealRootResults() }
    let rows = results
    let choice = collecting?.choiceRow
    if selectedChoice != nil {
      if delta > 0, let first = rows.first { select(first.id) } else if delta < 0, itemsWait { select(nil) }
      return
    }
    if rows.isEmpty, delta < 0, let choice { return select(choice.id) }
    guard !rows.isEmpty else {
      // Without rows an arrow key still chooses the view's own action again.
      if current.held { select(nil) }
      return
    }
    guard let current = rows.firstIndex(where: { $0.id == selection }) else {
      select(rows[0].id)
      return
    }
    if let tile = tilePosition(rows[current].row.id) {
      let next = tile.index + delta * tile.grid.columns
      if tile.grid.targets.indices.contains(next), let target = tile.grid.targets[next],
        let row = rows.first(where: { $0.row.id == target })
      {
        select(row.id)
        return
      }
      // Off the grid's top or bottom row: carry on from its first or last tile, as a list would.
      let tiles = Set(tile.grid.targets.compactMap { $0 })
      let edge =
        delta < 0
        ? rows.firstIndex { tiles.contains($0.row.id) } : rows.lastIndex { tiles.contains($0.row.id) }
      if let edge, rows.indices.contains(edge + delta) {
        select(rows[edge + delta].id)
      } else if delta < 0 {
        select(nil)
      }
      return
    }
    let grid = collection.flatMap { $0.isGrid ? $0 : nil }
    if let grid {
      let column = gridColumn?.id == selection ? gridColumn?.column : nil
      let kept = column ?? grid.line(of: current).map { current - grid.lines[$0].rows.lowerBound } ?? 0
      if let next = grid.index(from: current, lines: delta, column: kept) {
        select(rows[next].id)
        gridColumn = (rows[next].id, kept)
        return
      }
    }
    if grid != nil || current == 0, delta < 0, choice != nil || itemsWait {
      select(choice?.id)
      return
    }
    if grid != nil { return select(rows[current].id) }
    let next = rows[min(max(current + delta, 0), rows.count - 1)]
    select(next.id)
    if case .field(let name)? = next.row.actions.first?.kind, formAction != nil, page?.fields[name] != nil {
      focusPageText(name, turn: pageTurn)
    }
  }
  /// The column ↑ and ↓ keep across a grid's shorter lines, for the cell they left selected.
  @ObservationIgnored private var gridColumn: (id: String, column: Int)?
  /// A click on a row: selects it, or on the selected root row with a filled draft, runs it like
  /// Return. True when the caller should run Return.
  func click(_ id: String) -> Bool {
    if id == background?.result.id { return true }
    if command == nil, overlay == nil, !conversing, id == selection, !base.fields.isEmpty { return true }
    select(id)
    return false
  }
  /// A click on a page's target selects it and runs it. It counts only on the page it was made on, so a
  /// click that raced a new answer or view is ignored.
  @discardableResult func clickTarget(_ id: String, revision: String) -> Bool {
    guard let page, overlay == nil, revision == (page.targetRevision ?? pageTurn),
      let target = results.first(where: { $0.row.id == id })
    else {
      return false
    }
    runRow(target)
    return true
  }

  // MARK: Return, fields and the input

  /// The open command's Markdown body.
  var body: String? { command?.body }
  private var formAction: RowAction? { conversing ? nil : command?.formAction }
  var viewActions: [RowAction] { formAction.map { [$0] } ?? command?.headerActions ?? [] }
  var viewTitle: String? {
    guard !conversing, !inDetail, command?.problem == nil else { return nil }
    guard let title = command?.shown.view.title, !title.allSatisfy(\.isWhitespace) else { return nil }
    return title
  }
  var hidesSearch: Bool {
    (formAction != nil || confirming && openDetails.last?.permissionID == nil) && overlay == nil
  }

  /// The open command's name, for the input placeholder and the footer.
  var commandName: String? { command?.descriptor?.name }
  private var agentOwnsCommandInput: Bool {
    command != nil && !conversing && command?.ownsInput == false
  }
  var commandPlaceholder: String? {
    guard let descriptor = command?.descriptor else { return nil }
    if let field = descriptor.inputField { return field.placeholder ?? field.label ?? descriptor.name }
    if descriptor.filtersItems { return "Filter " + descriptor.name }
    if blocksNewQuestion { return descriptor.name }
    return descriptor.asksAbout ? "Ask about \(descriptor.name)…" : "Ask agent…"
  }
  var returnAsksAgent: Bool {
    // A busy agent must not redirect a question to the page's default action.
    store.agentConnected && !hidesSearch && agentOwnsCommandInput && overlay == nil
      && selectedRow?.row.actions.first == nil && command?.promptedRun == nil
  }
  /// The open command or action prompt waits for Return.
  var submits: Bool { command?.submits == true }
  /// Return runs the selected item. With none selected, a submit command sends what is typed and
  /// filled in as its `submit` action, a page runs the view's own actions, and a conversation sends the
  /// follow-up.
  var selected: Result? {
    if overlay == nil, let edit = pageTextEdit, let field = page?.fields[edit.name] {
      if formAction != nil { return viewRow }
      return Result(
        provider: command?.id ?? "",
        row: Row(id: field.id, title: field.label, actions: [RowAction(.field(field.name), title: "Save")]))
    }
    if overlay == nil, !inDetail {
      if let row = viewRow, formAction != nil { return row }
      if command?.promptedRun != nil { return command?.submission() }
    }
    if let row = selectedRow { return row }
    if confirming { return nil }
    if returnAsksAgent || !conversing && command?.runningAction != nil { return nil }
    guard !conversing, let submission = command?.submission() else { return viewRow }
    return submission
  }
  /// What Return does: the selected row's first action, or in a conversation with nothing selected,
  /// sending the follow-up. At the root it includes the filled fields for the selected row.
  var returnAction: RowAction? {
    if arriving?.command?.runningAction != nil { return nil }
    if returnAsksAgent { return RowAction(.ask) }
    guard let action = selected?.row.actions.first else {
      return conversing && !confirming ? .send(input) : nil
    }
    return applyingDraft(to: action)
  }
  /// A hotkey uses the draft only when it names the item being filled in.
  func applyingDraft(to action: RowAction, for hotkey: HotkeyTarget? = nil) -> RowAction {
    let draft = drafted
    guard !draft.isEmpty, let row = selectedRow, row.rootExtensionRow != nil,
      case .run(var address) = action.kind, !address.link
    else { return action }
    if let hotkey {
      guard let selected = directory.hotkeyTarget(of: row, atRoot: true),
        selected.target == hotkey.target, selected.item == hotkey.item,
        selected.entryList == hotkey.entryList
      else { return action }
    }
    if row.rootExtensionRow == .command, address.action == nil,
      extensions.commands[row.provider]?.manifest.submitFields == true
    {
      address.action = "submit"
    }
    address.fields = draft.merging(address.fields ?? [:]) { _, fixed in fixed }
    var draftedAction = action
    draftedAction.kind = .run(address)
    return draftedAction
  }
  /// The visible slots: inside a command the bar itself takes the first text field.
  var fieldSlots: [Field] {
    guard !conversing, overlay == nil else { return [] }
    if let command {
      guard let descriptor = command.descriptor else { return [] }
      let main = descriptor.inputField?.name
      return descriptor.fields.filter { $0.inSearchBar && $0.name != main }
    }
    return rootFieldLayout.slots
  }
  private var rootFieldLayout: (slots: [Field], entry: (row: Result, field: Field)?) {
    guard command == nil, !conversing, overlay == nil,
      let row = selectedRow,
      row.rootExtensionRow != nil || row.matchedCommandField != nil || directory.host(row.provider) != nil
    else { return ([], nil) }
    // Count the keyword-bound field before hiding it; a second text field still gets its slot.
    let bound = row.keywordArgument?.field ?? row.matchedCommandField
    let fields = row.row.editableRootFields(from: row.provider, keywordField: bound) { target in
      if row.rootExtensionRow == .command { return directory.behavior(of: target)?.descriptor?.fields ?? [] }
      return directory.availableFields(target, in: configuration)
    }
    if fields.count == 1, let field = fields.first, field.type == .text {
      return ([], composedInput == input && arriving == nil ? (row, field) : nil)
    }
    guard row.rootExtensionRow != nil else { return ([], nil) }
    return (fields.filter { $0.name != bound }, nil)
  }
  var hasFieldNavigation: Bool {
    guard command == nil else {
      return !fieldSlots.isEmpty || !pageFieldNames.isEmpty || collectionChoice != nil
    }
    let layout = rootFieldLayout
    return !layout.slots.isEmpty || layout.entry != nil
  }
  /// Values filled in at the root for the selected row; dropped when the selection moves or
  /// the panel is dismissed. Only the row itself takes them: an action chosen in ⌘K runs as captured.
  private var drafted: [String: String] {
    guard command == nil, !conversing, overlay == nil else { return [:] }
    var fields = base.fields
    // As shown, even before the rows of a newer keystroke arrive: Return runs what is on screen.
    if let argument = selectedRow?.keywordArgument { fields[argument.field] = argument.text }
    return fields
  }
  /// The current values by name: the open command's fields, or the root draft. Unfilled is absent.
  var fieldValues: [String: String] {
    if let command, !conversing { return command.request().fields }
    return conversing || overlay != nil ? screen.fields : drafted
  }
  /// Fills in a declared field. Inside a command it is an edit like typing: it reruns the command,
  /// or in a submit command waits for Return.
  func setField(_ name: String, to text: String) {
    guard fieldSlots.contains(where: { $0.name == name }) else { return }
    let value = text.singleLineInput
    guard command != nil else {
      let hadDraftRow = base.draftRow != nil
      base.fields[name] = value.isEmpty ? nil : value
      pickFieldRow()
      if hadDraftRow, base.draftRow == nil { publish(resizing: true) }
      return
    }
    command?.fill(name, with: value)
    pendingReturn = nil
    resetSelection()
    refresh(typed: true)
  }
  /// A canvas event counts only on the command page that declared the control.
  func changeField(_ change: Page.Control.Change, turn: String) {
    guard arriving == nil, !conversing, !inDetail, overlay == nil, turn == pageTurn else { return }
    finishPageText()
    guard turn == pageTurn, command?.problem == nil else { return }
    switch command?.edit(change) {
    case .invalidDraft(let name): return focusPageText(name, turn: turn)
    case .ignored, nil: return
    case .changed: break
    }
    if fieldStep?.change.name == change.name {
      fieldStep?.timer.cancel()
      fieldStep = nil
    }
    pendingReturn = nil
    actionProblem = nil
    // Like typing, another choice starts at the first match, unless the keys are on the choice.
    if collectionChoice != nil, selectedChoice == nil { resetSelection() }
    if command?.runningSubmission == true || !advanceCanvasWork() { draw() }
  }
  private var pageFieldNames: [String] {
    guard overlay == nil, arriving == nil else { return [] }
    return page?.textFields.map(\.name) ?? []
  }

  private struct PageTextEdit {
    let turn: String
    let name: String
    var text: String
    var changed = false
  }
  private var pageTextEdit: PageTextEdit?
  var focusedPageField: String? { pageTextEdit?.name }
  private var keepsDraftOnHide: Bool {
    formAction != nil || (pageTextEdit != nil && visibleCommand?.behavior is HostScreen)
  }
  /// The renderer can recreate the native editor after hiding. Restore what was typed from the draft.
  var pageForPresentation: Page? {
    var page = self.page
    if let edit = pageTextEdit, edit.changed, edit.turn == pageTurn {
      page?.fill(edit.name, with: edit.text, invalid: nil)
    }
    return page
  }

  func focusPageText(_ name: String, turn: String) {
    guard turn == pageTurn, pageFieldNames.contains(name), pageTextEdit?.name != name else { return }
    finishPageText()
    guard turn == pageTurn, let field = page?.fields[name] else { return }
    speech?.stop(.edit)
    focusTarget = nil
    pageTextEdit = PageTextEdit(turn: turn, name: name, text: field.text)
    select(results.first { $0.row.id == field.id }?.id)
    surface?.present(.selection, presentation)
  }

  func editPageText(_ name: String, to text: String, turn: String) {
    guard let edit = pageTextEdit, edit.name == name, edit.turn == turn else { return }
    pageTextEdit?.text = text.singleLineInput
    pageTextEdit?.changed = true
    if current.held { select(selection) }
  }

  func suggestPageText(_ name: String, value: String, turn: String) {
    guard turn == pageTurn, let field = page?.fields[name], field.isText else { return }
    if focusedPageField == name { pageTextEdit = nil }
    changeField(.init(name: name, value: value, phase: .commit), turn: turn)
    if formAction != nil { focusPageText(name, turn: turn) }
  }

  func blurPageText(_ name: String, turn: String) {
    guard pageTextEdit?.name == name, pageTextEdit?.turn == turn else { return }
    finishPageText()
  }

  /// The AppKit field holds the live text. Only leaving it updates the page or sends a request.
  private func finishPageText() {
    guard let edit = pageTextEdit else { return }
    pageTextEdit = nil
    if edit.changed, edit.turn == pageTurn, let field = page?.fields[edit.name] {
      if field.canonical(edit.text) == nil {
        command?.markInvalid(edit.name, text: edit.text)
      } else if field.canonical(edit.text) != field.value || field.invalidText != nil {
        changeField(.init(name: edit.name, value: edit.text, phase: .commit), turn: edit.turn)
      }
    }
    draw()
  }

  /// Horizontal arrows belong to the search editor until it is empty, except in a grid, where they walk
  /// the cells, and on the choice above a collection.
  func stepField(_ delta: Int) -> Bool {
    guard focusedField == nil, focusedPageField == nil, overlay == nil, arriving == nil else { return false }
    if selectedChoice == nil, collection?.isGrid == true {
      let rows = results
      let current = rows.firstIndex { $0.id == selection }
      // With no cell selected, the input still has the first say in a submit command or a question.
      guard !rows.isEmpty, current != nil || !itemsWait else { return false }
      select(rows[current.map { min(max($0 + delta, 0), rows.count - 1) } ?? 0].id)
      return true
    }
    guard input.isEmpty || selectedChoice != nil, let selected = selectedRow else { return false }
    if let tile = tilePosition(selected.row.id) {
      var next = tile.index + delta
      while tile.grid.targets.indices.contains(next),
        next / tile.grid.columns == tile.index / tile.grid.columns
      {
        if let target = tile.grid.targets[next], let row = results.first(where: { $0.row.id == target }) {
          select(row.id)
          break
        }
        next += delta
      }
      return true
    }
    guard case .field(let name)? = selected.row.actions.first?.kind, let field = control(name),
      !field.isText
    else { return false }
    let value = field.steppedValue(delta, wrapping: false)
    if value != field.value {
      if let delay = field.definition.keyStepCommitDelay {
        previewFieldStep(name, value: value, delay: delay)
      } else {
        changeField(.init(name: name, value: value, phase: .commit), turn: pageTurn)
      }
    }
    return true
  }

  private func tilePosition(_ target: String) -> (grid: PageTileGrid, index: Int)? {
    guard overlay == nil, let grid = surface?.tileGrid(containing: target, turn: pageTurn),
      let index = grid.targets.firstIndex(of: target)
    else { return nil }
    return (grid, index)
  }

  private var fieldStep: (change: Page.Control.Change, turn: String, timer: Task<Void, Never>)?

  private func previewFieldStep(_ name: String, value: String, delay: Duration) {
    if let fieldStep, fieldStep.change.name != name { finishFieldStep() }
    let turn = pageTurn
    changeField(.init(name: name, value: value, phase: .preview), turn: turn)
    let commit = Page.Control.Change(name: name, value: value, phase: .commit)
    fieldStep = (
      commit, turn,
      Task { [weak self] in
        guard (try? await Task.sleep(for: delay)) != nil else { return }
        self?.finishFieldStep()
      }
    )
  }

  private func finishFieldStep() {
    guard let step = fieldStep else { return }
    fieldStep = nil
    step.timer.cancel()
    changeField(step.change, turn: step.turn)
  }

  private func rejectField(_ name: String, in state: CommandScreen) {
    if state.visit == command?.visit, state.page?.fields[name]?.invalidText != nil {
      return focusPageText(name, turn: pageTurn)
    }
    actionProblem = "Invalid value for \(name)"
    draw()
  }

  /// The field slot that has the keyboard, by name; nil is the input. Only a declared name counts, so
  /// the input takes the keys back when the slots go away. A click into a field sets it too.
  var focusedField: String? {
    get { focusTarget.flatMap { name in fieldSlots.contains { $0.name == name } ? name : nil } }
    set {
      focusTarget = newValue
      if newValue != nil { finishPageText() }
      if focusedField != nil { pickFieldRow() }
    }
  }
  private var focusTarget: String?
  /// Focusing or filling a slot at the root picks the row it belongs to, so a pattern arriving no longer
  /// takes the selection and the draft with it.
  private func pickFieldRow() {
    guard command == nil, let selection else { return }
    current.reset = false
    select(selection)
  }
  /// Tab opens a lone root text field. Otherwise Tab and Shift+Tab cycle through the input and slots.
  @discardableResult func moveFocus(_ delta: Int) -> Bool {
    if delta == 1, let (row, field) = rootFieldLayout.entry,
      case .run(let address)? = row.row.actions.first?.kind
    {
      speech?.stop(.edit)
      go(address, from: row.provider, holding: false, draftingRun: row.rootExtensionRow == .item)
      focusTarget = command?.descriptor?.inputField?.name == field.name ? nil : field.name
      return true
    }
    let choice = collectionChoice
    let names: [String?] =
      hidesSearch
      ? pageFieldNames.map(Optional.some)
      : [nil] + fieldSlots.map(\.name) + pageFieldNames + (choice.map { [$0.name] } ?? [])
    guard names.count > 1 || hidesSearch && !names.isEmpty else { return false }
    let index =
      names.firstIndex(of: focusedPageField ?? focusedField ?? selectedChoice?.name) ?? (delta > 0 ? -1 : 0)
    let next = names[(index + delta + names.count) % names.count]
    if let next, pageFieldNames.contains(next) {
      focusPageText(next, turn: pageTurn)
    } else {
      let leavesChoice = selectedChoice != nil
      finishPageText()
      focusedField = next == choice?.name ? nil : next
      if let next, next == choice?.name {
        select(collecting?.choiceRow?.id)
      } else if leavesChoice {
        resetSelection()
        publish()
      }
    }
    return true
  }
  /// Used by the native field, including paste and IME edits that arrive without a shortcut.
  func editInput(_ edit: InputEdit) {
    guard !refusePermissionEdit() else { return }
    actionProblem = nil
    // Typing in the action panel's empty field closes it, and what the field shows is the input: never
    // joined to the earlier input, which would rewrite the field under an input method's marked text.
    closeActions()
    // Typing while a command is being entered goes to it: the switch happens now, and what the edit
    // inserted into the input being left, wherever the caret was, is what is typed into the new one.
    if let arrival = arriving {
      let old = input
      let left = conversing
      showArrival()
      input = edit.base == old ? arrival.input + edit.inserted : edit.text
      if left { draw() }
      return
    }
    input = edit.text
  }
  /// An edit that leaves `text` in the field, as typed at its end.
  func editInput(_ text: String) { editInput(InputEdit(text, from: input)) }
  /// A transcript: like typing, speech during a screen switch switches at once, and it is the whole input.
  func dictate(_ text: String) {
    guard openDetails.last?.permissionID == nil else { return }
    actionProblem = nil
    let left = arriving != nil && conversing
    showArrival()
    input = text
    if left { draw() }
  }
  /// The input the root's rows were composed for. Until the rows of an edit are there (normally after
  /// `RootCommand.patternHold`), the previous ones still show.
  private var composedInput = ""
  private var homeRows: [Result] = []
  /// Keep the query on the result itself: a menu or a saved screen can outlive its list.
  private func stalePattern(_ row: Result?) -> Bool {
    guard let query = row?.patternInput else { return false }
    return !query.utf8.elementsEqual(input.utf8)
  }
  private func staleRun(_ result: Result) -> RowAction? {
    guard stalePattern(result) else { return nil }
    let action = result.row.actions.first ?? result.row.pendingRun.map { .run($0) }
    guard case .run(let address) = action?.kind, address.action != nil else { return nil }
    return action
  }
  /// Return runs the visible row immediately unless its pattern arguments belong to an earlier edit.
  /// A live command waits for a pending rerun. If the rerun fails, shows a permission gate, or changes
  /// the selected item or its action, the queued Return is dropped. Clicks on items and Return that sends
  /// an agent draft run at once, as do submit commands, conversations, switches and overlays. A Return
  /// with nothing to run does not wait. A waiting Return is decided again when the rerun answers, as a
  /// `replay`. An edit, a pick, a switch or hiding calls it off. ⌘↩ never waits: it asks the agent with
  /// what is typed.
  enum ReturnPlan { case run, wait, refuse }
  func returnPlan(replay: Bool = false) -> ReturnPlan {
    // Escape already left this draft, even if the launcher is still waiting for its first results.
    if conversing, arriving?.back == true { return .refuse }
    if permissionReturnBlocked, openDetails.last?.permissionID != nil { return .refuse }
    if current.held { return .refuse }
    guard !conversing, arriving == nil, overlay == nil else { return .run }
    // A compact root hides its card as soon as the query is cleared. While home is still
    // resolving, neither the previous selection nor a hidden suggestion may take Return.
    if command == nil, !showsCard, composedInput != input || awaitsPattern { return .refuse }
    if command == nil, !replay, let row = selected, staleRun(row) != nil {
      return search.isSearching || search.runningPatterns.contains(row.provider) ? .wait : .refuse
    }
    if let command {
      if command.visit == calendarPermissionVisit { return .refuse }
      guard !inDetail, !submits else { return .run }
      if !replay, returnAsksAgent { return .run }
      if command.awaitsRerun { return .wait }
      if replay, command.problem != nil || command.showsPermissionGate { return .refuse }
    }
    return .run
  }
  /// A pattern that matched what is typed is still running at the root, so the list has no Ask agent yet
  /// and an empty list is not "No results".
  var awaitsPattern: Bool { command == nil && !conversing && !search.runningPatterns.isEmpty }
  /// A waiting Return holds the row and action it would have run when pressed (`replayReturn`).
  private var pendingReturn: (row: Result, action: RowAction)?
  /// The form field selected when a submit cleared the selection, for a reply that keeps the form.
  private var submittedField: String?
  private var returnTarget: (row: Result, action: RowAction)? {
    guard let row = selected ?? viewRow, let action = row.row.actions.first ?? staleRun(row) else {
      return nil
    }
    return (row, applyingDraft(to: action))
  }

  /// A click runs the row and action the user saw, even if a replacement view is on its way.
  func runRow(_ result: Result, action chosen: RowAction? = nil) {
    guard let row = results.first(where: { $0.id == result.id }) else { return }
    // A row with nothing to run is still picked, so its detail shows.
    select(row.id)
    guard let action = chosen ?? result.row.actions.first else { return }
    if chosen != nil {
      guard actions(of: row).contains(action) else { return }
    } else {
      guard row.row.actions.first == action, arriving?.command?.runningAction == nil else { return }
    }
    run(chosen ?? applyingDraft(to: action))
  }
  /// Return, a button or a menu item: the action chosen, else what Return does (`returnPlan`), from the
  /// row it belongs to. What is not the screens' goes to the panel.
  func run(_ chosen: RowAction? = nil, fromView: Bool = false) {
    if chosen == nil, current.held { return }
    var chosen = chosen
    var fromView = fromView
    if pageTextEdit != nil {
      finishPageText()
      if chosen == nil {
        guard formAction != nil, let submit = viewActions.first else { return }
        chosen = submit
        fromView = true
      }
    }
    // What runs takes the input from dictation first, so a later transcript cannot rewrite it.
    speech?.stop(.run)
    let plan = chosen == nil ? returnPlan() : .run
    if plan == .wait {
      pendingReturn = returnTarget
      return
    }
    pendingReturn = nil
    guard plan == .run, let (action, selected) = pick(chosen) else { return }
    let result = fromView ? viewRow : selected
    if !activate(action, from: result) { performOnSurface(action, from: result, recording: true) }
  }

  // MARK: Switching screens

  /// The screen being switched to while its first content is on its way: a command (nil for the root)
  /// and its input. Until it arrives, or `arrivalDeadline` passes, the screen being left stays exactly as
  /// it was, so the panel's content and height change together in one step (`arrive`). Collapsing at once
  /// and growing on arrival was tried and rejected: a command with many items flashed small, then large.
  @MainActor private struct Arrival {
    var command: CommandScreen?
    private let rootInput: String
    var input: String { command?.input ?? rootInput }
    /// Going back (Escape): a second Escape waits for it instead of calling it off.
    var back = false
    /// A pushed screen remembers the screen it leaves only once it shows, so a push called off leaves
    /// no step back behind.
    var pushes = false

    init(command: CommandScreen?, input: String?, back: Bool = false, pushes: Bool = false) {
      self.command = command
      if let input { self.command?.input = input }
      rootInput = input?.singleLineInput ?? ""
      self.back = back
      self.pushes = pushes
    }
  }
  private var arriving: Arrival?
  @ObservationIgnored private var deadline: Task<Void, Never>?
  var arrivalDeadline: Duration = .milliseconds(150)
  /// The command requests go to: the arriving one during a switch, else the open one.
  private var target: CommandScreen? {
    get { arriving.map(\.command) ?? command }
    set {
      if arriving != nil { arriving?.command = newValue } else { command = newValue }
    }
  }
  /// The open command's running request.
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []
  @ObservationIgnored private var textSave: Task<Void, Never>?
  /// The busy state (Running…, the spinner) shows only once a request's process has run this long, so a
  /// quick answer replaces the screen without it flashing first, whether Return, a link or a hotkey asked.
  /// Waiting for dictation to settle does not count.
  var busyDelay: Duration = .milliseconds(400)
  @ObservationIgnored private var busyTimer: Task<Void, Never>?
  @ObservationIgnored private var ranLong = false
  /// The open command's request has run for `busyDelay`.
  var showsBusy: Bool { ranLong && command?.busy == true }
  @ObservationIgnored private var generation = 0
  /// Stops the screen's request and the root's search. When advancing work on the same command,
  /// its queued edits and Return stay pending.
  func cancelWork(preservingPending: Bool = false) {
    if !preservingPending { pendingReturn = nil }
    generation += 1
    if !preservingPending { finishTextSavesInBackground() }
    for task in tasks { task.cancel() }
    tasks.removeAll()
    textSave = nil
    busyTimer?.cancel()
    ranLong = false
    search.cancel()
    command?.stop()
    if !preservingPending { command?.discardPending() }
  }
  /// A committed text setting also saves when a click takes the user out of the page.
  private func finishTextSavesInBackground() {
    guard let state = command else { return }
    let queued = state.pendingTextSaves
    guard textSave != nil || !queued.isEmpty else { return }
    let running = textSave
    tasks.removeAll { $0 == running }
    let id = UUID()
    backgroundRuns[id] = Task { [weak self] in
      await running?.value
      for request in queued {
        if case .deferred(let perform) = state.behavior.work(for: request) { _ = await perform() }
      }
      self?.backgroundRuns[id] = nil
    }
  }
  /// Stays on the current screen: a switch still waiting for its content is called off.
  private func stopArriving() {
    arriving = nil
    deadline?.cancel()
    deadline = nil
  }
  /// Switches to a screen once its first content is there: a command's first view, or the root's
  /// built-in results. The current screen stays as it is meanwhile; after `arrivalDeadline` the new one
  /// shows anyway, quietly loading, so a slow process does not make Return feel dead. A command
  /// answered without a process switches at once. Ending a conversation waits the same way. Not
  /// `holding`, it shows at once: the panel just showed, and there is no screen worth keeping.
  private func arrive(
    _ command: CommandScreen?, input: String? = nil, back: Bool = false, holding: Bool = true,
    pushes: Bool = false
  ) {
    stopArriving()
    cancelWork()
    arriving = Arrival(command: command, input: input, back: back, pushes: pushes)
    refresh(opening: command != nil && !back)
    guard arriving != nil else { return }
    guard holding else { return passDeadline() }
    deadline = Task { [weak self] in
      guard let self, (try? await Task.sleep(for: arrivalDeadline)) != nil else { return }
      passDeadline()
    }
  }
  /// The arrival's deadline: the screen being switched to shows now, quietly loading if its content is
  /// not there yet. Tests pass it themselves to order it against the content and the page's measurement.
  func passDeadline() {
    guard arriving != nil else { return }
    showArrival()
    publish()
  }
  /// Makes the arriving screen the visible one. The caller publishes its content in the same turn. Leaving
  /// the agent's screen this way, not by Escape from an empty question, finds the screen under it started
  /// over: its selection from the first row, its input the arrival's, and the root's draft gone.
  private func showArrival() {
    guard let arrival = arriving else { return }
    overlay = nil
    if case .cancelTurn = base.details.last?.confirmedAction?.kind { base.closeDetail(over: "") }
    if arrival.pushes { rememberScreen() }
    let conversed = conversing
    if conversed {
      closeConversation()
      base.fields = [:]
    }
    let entering = arrival.command?.id != command?.id
    if entering, command == nil { base.fields = [:] }
    pageTextEdit = nil
    command = arrival.command
    if entering || conversed { screen.startSelectionOver() }
    if command == nil { input = arrival.input }  // The command already has its input from the address.
    stopArriving()
    if entering {
      screen.rows = []
      sizeList()
    }
  }
  /// What sources answer changed without the user: the installed apps, the extension catalog or which
  /// sources are on. The root composes again. An open command decides whether its view depends on
  /// what changed.
  func commandDataChanged(connectionChanged: Bool = false) {
    if target?.behavior.refreshes(after: nil) == true || connectionChanged && target == nil && !conversing {
      refresh()
    } else if connectionChanged {
      publish()
    }
  }
  func sourcesChanged(_ ids: Set<String>) {
    if let target, !target.behavior.refreshes(after: ids) { return }
    refresh()
  }
  /// A configuration was applied: the sources it switched on or off answer again, the last action's
  /// problem goes, and the panel draws the rest (text size, appearance). Nil when only its file was read.
  func applied(switching switched: Set<String>?) {
    if let switched {
      actionProblem = nil
      sourcesChanged(switched)
    } else {
      commandDataChanged()
    }
    draw()
  }
  /// `typed`: the input was edited, which a command's context ignores unless an address set it.
  func refresh(typed: Bool = false, grantedPermission: Bool = false, opening: Bool = false) {
    guard !conversing || arriving != nil else { return }
    let input = arriving?.input ?? self.input
    if let state = target {
      if state.visit == calendarPermissionVisit { return publish() }
      var request = state.request(includeDrafts: state.next != .rerun)
      // Recheck the preview after a permission grant, including submit-only commands. The
      // action that led to the gate still requires a fresh user submission.
      if grantedPermission, state.showsPermissionGate {
        request.cause = .address
        request.action = nil
      }
      if state.runningSubmission, state.page?.fields.isEmpty == false {
        target?.refreshAfterSubmission(typed: typed)
        return publish()
      }
      let work = state.behavior.work(for: request)
      guard case .keepView = work else {
        return answer(work, for: request, typed: typed, canPrompt: opening)
      }
      showArrival()
      publish()
      return
    }
    searchRoot(input)
  }

  private func searchRoot(_ input: String, initial: (id: String, view: ProviderView)? = nil) {
    cancelWork()
    search.search(
      input, speaking: speech?.speaking == true, allowsAgent: !blocksNewQuestion,
      initial: initial, sleep: input.isEmpty && surface?.isShown == true ? readSleep : nil
    ) { [weak self] in
      self?.show($0)
    }
  }
  /// A visit's field submissions run in order, ahead of any deferred live edit.
  @discardableResult
  private func advanceCanvasWork(after problem: String? = nil) -> Bool {
    while let (request, typed) = target?.takePending(), let behavior = target?.behavior {
      let work = behavior.work(for: request)
      if case .keepView = work { continue }
      if let problem { actionProblem = problem }
      answer(work, for: request, typed: typed, canPrompt: request.cause == .submission)
      return true
    }
    return false
  }
  /// Answers a command's request as `work` says: what fails or is answered at once shows now, and a
  /// process's answer once it is there, unless another request or visit replaced it meanwhile.
  private func answer(
    _ work: CommandWork, for request: CommandScreenRequest, typed: Bool, canPrompt: Bool = false,
    turn restoredTurn: String? = nil
  ) {
    let speaking = speech?.speaking == true
    cancelWork(preservingPending: true)
    target?.begin(request)
    let turn =
      restoredTurn ?? target.flatMap { $0.keepsTurn(for: request) ? $0.turn : nil } ?? UUID().uuidString
    // The user did not cause it by typing, so what it shows becomes its context.
    let remembered =
      request.cause == .refresh ? target?.remembersShown == true : !typed || request.cause != .rerun
    switch work {
    case .keepView: return
    case .unavailable(let problem):
      let bound = request.cause == .refresh ? returnBinding : nil
      pageTextEdit = nil
      target?.unavailable(problem)
      showArrival()
      if let bound { holdReturn(unlessStill: bound) }
      sizeList()
      publish()
      replayReturn()
    case .immediate(let outcome):
      accept(outcome, for: request, turn: turn, remembered: remembered)
    case .gate(let gate):
      if canPrompt, let state = target, shouldRequestCalendarAccess(for: gate, in: state) {
        var retry = request
        retry.action = nil
        retry.cause = .address
        requestCalendarAccess { navigator in
          navigator.answer(state.behavior.work(for: retry), for: retry, typed: typed)
        }
      }
      accept(.view(gate), for: request, turn: turn, remembered: remembered)
    case .deferred(let answered):
      target?.run(request)
      let version = generation
      let visit = target?.visit
      let task = Task { [weak self] in
        if speaking, (try? await Task.sleep(for: .milliseconds(350))) == nil { return }
        if self?.generation == version, request.cause != .refresh { self?.timeBusy(version) }
        let outcome = await answered()
        guard let self else { return }
        // A newer request cancelled this one's timer and may have started its own.
        if generation == version { busyTimer?.cancel() }
        // Only the visit and the run that asked take what it was answered with.
        @MainActor func current() -> Bool {
          !Task.isCancelled && generation == version && target?.visit == visit
        }
        guard current() else { return }
        if request.cause == .refresh, !canRead {
          // Covered or edited meanwhile. The read stays due and asks again once that ends.
          command?.stop()
          return
        }
        textSave = nil
        if request.cause == .submission {
          let problem: String? =
            if case .problem(_, let summary) = outcome {
              request.action.map { "\($0) failed. \(summary)" } ?? summary
            } else { nil }
          if advanceCanvasWork(after: problem) { return }
        }
        accept(outcome, for: request, turn: turn, remembered: remembered)
      }
      tasks.append(task)
      if let name = request.fieldChange?.name, request.cause == .submission,
        target?.page?.fields[name]?.isText == true
      {
        textSave = task
      }
      if request.cause != .refresh { draw() }
    }
  }

  // MARK: Automatic refresh

  /// Waits for a view's `refreshAfterMs`. Tests pass a clock they advance.
  @ObservationIgnored var readSleep: @Sendable (Duration) async throws -> Void = {
    try await Task.sleep(for: $0, tolerance: min($0 / 10, .milliseconds(100)))
  }
  /// The timer of the read the open command's view asked for. It only marks the read `due`: one that comes
  /// due while the view is covered or the user is entering something waits for that to end.
  @ObservationIgnored private var read: (id: UUID, timer: Task<Void, Never>, due: Bool)?
  /// Whether the view can be read again unasked: it is on screen with nothing over it, and nothing the
  /// user is entering is still to be sent.
  private var canRead: Bool {
    guard surface?.isShown == true, arriving == nil, !conversing, overlay == nil, !inDetail,
      pageTextEdit == nil, let command, !command.hasUnsentInput
    else { return false }
    return !agentOwnsCommandInput || input.isEmpty
  }
  /// Follows what is drawn: a new view starts its timer, leaving it ends the timer, and uncovering it
  /// lets a read that came due meanwhile go ahead.
  private func scheduleRead() {
    guard let next = command?.nextRead else { return stopReading() }
    if read?.id != next.id {
      stopReading()
      let sleep = readSleep
      let timer = Task { [weak self] in
        guard (try? await sleep(next.delay)) != nil, let self, read?.id == next.id else { return }
        read?.due = true
        readIfDue()
      }
      read = (next.id, timer, false)
    } else if read?.due == true, canRead {
      // On a later turn: what uncovered the view, such as an action chosen in ⌘K, goes first.
      Task { [weak self] in self?.readIfDue() }
    }
  }
  private func stopReading() {
    read?.timer.cancel()
    read = nil
  }
  private func readIfDue() {
    guard let read, read.due, canRead, let command, command.nextRead?.id == read.id, !command.busy else {
      return
    }
    let request = command.readRequest()
    answer(command.behavior.work(for: request), for: request, typed: false)
  }
  /// What Return does and the selection it does it from, taken before a refresh replaces the view.
  private struct ReturnBinding {
    let selection: Selection
    let action: RowAction?
    /// The action a field sends when Return changes it.
    let fieldAction: String?
  }
  private var returnBinding: ReturnBinding {
    let action = returnAction
    let field: Page.Control? =
      if case .field(let name)? = action?.kind { control(name) } else { nil }
    return ReturnBinding(selection: current, action: action, fieldAction: field?.action)
  }
  /// The user did not cause a refresh, so Return keeps its row wherever that moved, and does only what it
  /// did before. With its row gone or its action changed, it does nothing until the user chooses again.
  private func holdReturn(unlessStill old: ReturnBinding) {
    var selection = old.selection
    // Return had nothing to do, so the new view's default takes nothing over.
    if selection.id == nil, !selection.held, old.action == nil { return }
    selection.touched = true
    selection.reset = false
    if let id = selection.id, id != collecting?.choiceRow?.id, !results.contains(where: { $0.id == id }) {
      selection.id = nil
      selection.held = true
    }
    // A form that replaced the view already took the keyboard.
    if let name = pageTextEdit?.name { selection.id = results.first { $0.row.id == "#field:" + name }?.id }
    screen.select(selection, over: baseTurn)
    guard !selection.held else { return }
    let new = returnBinding
    // Opening a row's detail only shows it, so its live content may change. The id of a row its author did
    // not name is its position, which can stand for another row now.
    let showsSameDetail =
      if case .detail? = old.action?.kind, case .detail? = new.action?.kind, let id = selectedTarget {
        !(id.hasPrefix("#") && id.dropFirst().allSatisfy(\.isNumber))
      } else { false }
    guard !showsSameDetail, new.action != old.action || new.fieldAction != old.fieldAction else { return }
    selection.held = true
    screen.select(selection, over: baseTurn)
  }
  /// Starts timing request `version`'s process for `busyDelay`, which a newer request cancels.
  private func timeBusy(_ version: Int) {
    let delay = busyDelay
    busyTimer = Task { [weak self] in
      // Cancelled once the process answered, even if its sleep had just ended.
      guard (try? await Task.sleep(for: delay)) != nil, !Task.isCancelled, let self, generation == version
      else { return }
      ranLong = true
      if showsBusy { draw() }
    }
  }
  /// Takes and draws what a request was answered with: a view or problem on the command, which arrives
  /// if it was on its way, or a saved run opened as a conversation.
  private func accept(
    _ outcome: CommandOutcome, for request: CommandScreenRequest, turn: String, remembered: Bool
  ) {
    let submittedField = submittedField
    self.submittedField = nil
    let bound = request.cause == .refresh ? returnBinding : nil
    switch outcome {
    case .done:
      command = nil
      pageTextEdit = nil
      dismiss()
      surface?.perform(.hide)
      return
    case .view(let view):
      if request.cause == .submission, let id = target?.id, view.home, view.diagnostic == nil,
        view.form == nil, view.save == nil
      {
        showArrival()
        focusTarget = nil
        showHome(initial: (id, view))
        return
      }
      if let save = view.save {
        showArrival()
        saveEntry(save.setting, values: save.values, from: command?.id)
        return
      }
      let hadForm = target?.shown.view.form != nil
      let pushed = target?.openingPushed == true
      target?.openingPushed = false
      if view.form != nil, !hadForm, !pushed, arriving == nil, target?.context != nil { rememberScreen() }
      if view.form == nil, hadForm, view.items.first?.permission == nil { _ = backSteps.popLast() }
      showArrival()
      let page = command?.makePage(view)
      if let page, !page.warnings.isEmpty, let id = command?.id {
        extensions.runtime?.extensionWarnings(id, view.warnings + page.warnings)
      }
      let previousTurn = pageTurn
      // A refresh keeps the turn, and with it the scroll position, unless it answers with another kind of view.
      let replaced =
        request.cause == .refresh && (view.form != nil || (page == nil) != (command?.page == nil))
      let turn = view.form != nil && hadForm ? previousTurn : replaced ? UUID().uuidString : turn
      let focused = command?.show(view, page: page, for: request, turn: turn, remembered: remembered) == true
      if request.input.isEmpty, view.layout == .grid, let id = command?.id,
        extensions.commands[id]?.manifest.recentItems == true, let rows = command?.screen.rows
      {
        // Keep personal ordering out of the original response and automatic agent context.
        command?.screen.rows = CollectionLayout.promotingRecentItems(rows, using: history.store)
      }
      if previousTurn != turn {
        pageTextEdit = nil
        if !focused, view.form != nil, let draft = page?.textFields.first {
          focusPageText(draft.name, turn: turn)
        }
      } else if let edit = pageTextEdit, page?.fields[edit.name]?.isText != true {
        pageTextEdit = nil
      }
      // A kept form, such as one that rejected a value, keeps the field the user was on.
      if let field = submittedField, view.form != nil, hadForm, !focused, selection == nil,
        results.contains(where: { $0.id == field })
      {
        screen.select(Selection(id: field, touched: true, reset: false), over: baseTurn)
      }
    case .problem(let problem, let summary):
      showArrival()
      if command?.shown.view.form != nil {
        command?.stop()
        actionProblem = summary
      } else {
        pageTextEdit = nil
        command?.fail(problem, remembered: remembered)
      }
    case .restore(let run):
      if hasBackgroundTurn {
        stopArriving()
        if run.id == agent.runID, !agent.busy { resumeTurn() } else { reportBackgroundTurn() }
        return
      }
      restore(run)
      return
    }
    if let bound { holdReturn(unlessStill: bound) }
    sizeList()
    publish()
    replayReturn()
  }
  /// Waits until no work is left, including work a refresh started while this was waiting.
  func settled() async {
    var seen = generation
    repeat {
      seen = generation
      for task in tasks + backgroundRuns.values { await task.value }
      await permissionTask?.value
      await search.settled()
    } while seen != generation || !backgroundRuns.isEmpty || permissionTask != nil
  }
  /// The root's list for what is typed.
  private func show(_ output: RootCommand.Output) {
    showArrival()
    let bound = output.refreshed && overlay == nil ? returnBinding : nil
    homeRows = output.home
    // Keep the draft visible without replacing any search results in the stored list.
    if !base.fields.isEmpty, let draft = listed.first(where: { $0.id == base.selection(over: "").id }),
      draft.rootExtensionRow == .command,
      draft.keywordArgument == nil || output.input == composedInput,
      !output.rows.contains(where: { $0.id == draft.id && $0.rootExtensionRow == .command }),
      output.rows.contains(where: { $0.provider == draft.provider && $0.patternInput != nil })
    {
      base.draftRow = draft
    } else {
      base.draftRow = nil
    }
    // A slow match can outlast the list hold. Keep its preview available for Return across an empty list.
    if output.rows.isEmpty, let row = selected, staleRun(row) != nil,
      search.runningPatterns.contains(row.provider)
    {
      base.rows = [row]
    } else {
      base.rows = output.rows
    }
    composedInput = output.input
    rootListProblem = output.firstProblem
    if let bound { holdReturn(unlessStill: bound) }
    publish(resizing: true)
    if let pending = pendingReturn, !search.runningPatterns.contains(pending.row.provider) {
      replayReturn()
    }
  }
  /// Only a named pattern action can take fresh arguments. Keep the destination and all run options.
  private func matchesReturn(_ action: RowAction, pending: RowAction, pattern: Bool) -> Bool {
    guard pattern, case .run(var old) = pending.kind, case .run(let fresh) = action.kind,
      old.action != nil
    else { return action == pending }
    old.input = fresh.input
    old.fields = fresh.fields
    return old == fresh
  }
  private func replayReturn() {
    guard let pending = pendingReturn else { return }
    switch returnPlan(replay: true) {
    case .wait: break
    case .refuse: pendingReturn = nil
    case .run:
      pendingReturn = nil
      if let row = results.first(where: { $0.id == pending.row.id }) {
        let pattern = pending.row.patternInput != nil
        guard !pattern || row.patternInput != nil, let first = row.row.actions.first,
          matchesReturn(applyingDraft(to: first), pending: pending.action, pattern: pattern)
        else { return }
        select(row.id)
      } else {
        // The view's own Return, such as a submission, is not a row.
        guard pending.row.patternInput == nil, let target = returnTarget, target.row.id == pending.row.id,
          target.action == pending.action
        else {
          return
        }
      }
      run()
    }
  }
  /// An item hotkey starts its own visit unless the open command owns the form values.
  private func commandState(for behavior: any CommandScreenBehavior, itemHotkey: Bool) -> CommandScreen {
    if var command, command.id == behavior.id, !itemHotkey || command.hasFormValues {
      if itemHotkey, command.promptedRun != nil { command.clearArguments() }
      return command
    }
    return CommandScreen(behavior)
  }
  /// Takes the user to an address. `origin` is the provider of the row it came from, which an address
  /// that omits its target names; any provider that is not a command means the root. An empty target
  /// is always the root. `submitted` marks the user activating a run action, which the first request says.
  /// `holding`: the screen being left stays until the new one has its content (`arrive`).
  func go(
    _ address: Address, from origin: String? = nil, submitted: Bool = false, holding: Bool = true,
    itemHotkey: Bool = false,
    trigger: RuntimeRecord.Trigger = .command, draftingRun: Bool = false, discardingPageText: Bool = false
  ) {
    let own = origin.flatMap { directory.isCommand($0) ? $0 : nil }
    let target = address.extensionName == nil ? own : address.targetID
    let destination = directory.destination(target)
    if answering {
      // A draft only fills the follow-up input. Other hotkeys must leave the answer alone.
      switch destination {
      case .agent: break
      case .command(let behavior) where behavior.descriptor?.keepsRunningAnswer == true:
        return reportAnswering()
      default: if trigger == .hotkey { return reportAnswering() }
      }
    }
    var address = address
    if let host = directory.host(target) { address = host.route(address, from: own) }
    if let command = extensions.unopenableLinkTarget(address, from: own) {
      return reportActionProblem("\(command.manifest.name) has no command page.")
    }
    guard let destination else {
      actionProblem = "No extension named \(target.map { Address(id: $0).extensionName ?? $0 } ?? "")"
      if command == nil, !conversing, overlay == nil, !inDetail,
        let target, let problem = extensions.problems[target],
        configuration.isEnabled(target, extensions: extensions.ids)
      {
        let repair = Ranking.repairRow(
          target, problem: problem, hasCommand: false, agentConnected: agentConnected)
        let needsResults = !base.rows.contains { $0.id == repair.id }
        revealRootResults()
        if needsResults { retainSelection() }
        select(repair.id)
        if needsResults { refresh() }
      }
      return
    }
    finishFieldStep()
    if discardingPageText { pageTextEdit = nil } else { finishPageText() }
    switch destination {
    case .agent:
      guard !hasBackgroundTurn else { return reportBackgroundTurn() }
      guard agentConnected else { return openAgentSettings(holding: holding) }
      fill(address.input ?? (address.link ? "" : input))
    case .root:
      backSteps.removeAll()
      arrive(nil, input: address.input ?? "", holding: holding)
    case .command(let behavior):
      let keepsPrevious = address.keepsPreviousScreen && !conversing && surface?.isShown != false
      var state =
        keepsPrevious ? CommandScreen(behavior) : commandState(for: behavior, itemHotkey: itemHotkey)
      if let invalid = state.enter(
        address, submitted: submitted, trigger: trigger, draftingRun: draftingRun)
      {
        return rejectField(invalid, in: state)
      }
      if keepsPrevious {
        state.openingPushed = true
      } else if address.link || state.visit != command?.visit {
        backSteps.removeAll()
      }
      if let required = state.promptedRun?.missingFields(in: state.request().fields).first {
        if trigger != .hotkey, command?.promptedRun != nil, submitted {
          focusedField = required == behavior.descriptor?.inputField?.name ? nil : required
          return reportActionProblem("Missing required field: " + required)
        }
        if behavior.descriptor?.fields.contains(where: { $0.name == required }) != true {
          return reportActionProblem("Missing required field: " + required)
        }
        focusTarget = required == behavior.descriptor?.inputField?.name ? nil : required
      }
      guard state.visit == command?.visit, !conversing else {
        return arrive(state, holding: holding, pushes: keepsPrevious)
      }
      if arriving == nil, state.runningSubmission, state.page?.fields.isEmpty == false,
        state.next == .submission
      {
        pendingReturn = nil
        // The form's drafts are on their way already; sending them again would save twice.
        if state.submitsForm, address.action == state.shown.view.form?.action { return }
        state.enqueue(state.request())
        state.begin()
        command = state
        return draw()
      }
      // The same screen: its request reruns in place.
      let field = selectedRow.flatMap { row in
        if case .field = row.row.actions.first?.kind { row.id } else { nil }
      }
      stopArriving()
      command = state
      cancelWork()
      if submitted, !address.link, address.action != nil {
        // A repeated Return must not pick an extension's action again from the old view or its replacement.
        if !address.keepsSelection {
          screen.select(Selection(touched: true, reset: false), over: baseTurn)
          submittedField = field
        }
      } else {
        resetSelection()
      }
      refresh(opening: true)
    }
  }
  /// An address from outside the panel: a hotkey's (`LauncherModel.press`), as Return on its item, or an
  /// external `wicket://` URL, which the user then runs with Return. A hidden panel shows at once on the
  /// address's screen, since it has no screen to hold; an open one follows it like a clicked link. Before
  /// the first extension scan (a URL that launched Wicket) it waits like `LauncherModel.press`, so the extension it names is known.
  /// Pressed again while the request it started still runs, a hotkey does nothing: the same binding, and
  /// no request replaced that one since (`generation`), such as one typing sent.
  func open(
    _ address: Address, from origin: String? = nil, submitted: Bool = false,
    pressed hotkey: HotkeyTarget? = nil
  ) {
    guard extensions.scanned else {
      Task { [weak self] in
        await self?.extensions.firstScan()
        self?.open(address, from: origin, submitted: submitted, pressed: hotkey)
      }
      return
    }
    if hotkey == nil, answering, address.targetID != "agent" { return reportAnswering() }
    let shown = surface?.isShown == true
    if shown, let hotkey, let pressed, pressed == (hotkey, generation), target?.busy == true { return }
    actionProblem = nil
    func arrive() {
      go(
        address, from: origin, submitted: submitted, holding: shown,
        itemHotkey: submitted && hotkey?.item != nil, trigger: hotkey == nil ? .command : .hotkey,
        discardingPageText: !shown)
      pressed = hotkey.map { ($0, generation) }
    }
    if let surface, !shown { surface.show(arriving: arrive) } else { arrive() }
  }
  @ObservationIgnored private var pressed: (hotkey: HotkeyTarget, generation: Int)?
  /// Shows an action failure without opening a command or starting a request.
  func reportActionProblem(_ problem: String) {
    if let surface, !surface.isShown {
      surface.show { [self] in actionProblem = problem }
    } else {
      actionProblem = problem
    }
  }
  /// A hotkey's copy, paste, open or reveal (`LauncherModel.press`), done as Return on its item would. The
  /// panel shows only to say why it could not, such as a paste without Accessibility access.
  func perform(_ action: RowAction, from result: Result? = nil) {
    if !activate(action, from: result) { performOnSurface(action, from: result, recording: false) }
    if actionProblem != nil, surface?.isShown == false { surface?.show { [self] in refresh() } }
  }
  private func performOnSurface(_ action: RowAction, from result: Result?, recording: Bool) {
    if surface?.perform(.run(action, from: recording ? result : nil)) == true,
      let result, case .open(let url) = action.kind,
      result.row.iconRefreshAction != nil, directory.isAvailable(result.provider, in: configuration)
    {
      extensions.refreshIcon(afterOpening: url, from: result)
    }
  }
  /// What the user runs, whoever asked: Return, a button, a menu item or a link. Moving between screens,
  /// sending questions and removing a hotkey happen here; effects on the panel and the system (copy,
  /// paste, open, recording a hotkey) are the panel's, and this returns false for them, except an open or
  /// reveal that `OpenPolicy` refuses: that does nothing but say why. `result` is the row it came from.
  @discardableResult
  func activate(_ action: RowAction, from result: Result? = nil) -> Bool {
    actionProblem = nil
    // Host forms save natively.
    if action == formAction, let host = (command?.behavior as? HostScreen)?.host {
      finishPageText()
      if let command, let problem = host.saveForm(command) {
        if let name = problem.field { focusPageText(name, turn: pageTurn) }
        reportActionProblem(problem.message)
      } else {
        restoreScreen()
      }
      return true
    }
    switch action.kind {
    case .run(let address):
      if address.action != nil, stalePattern(result) { return true }
      if let result { record(result) }
      // Activating a run action is the user's choice; following a link never is.
      let fromItem = result != nil && result?.rootExtensionRow != .command
      if address.runsInBackground {
        runInBackground(address, from: result?.provider, fromItem: fromItem)
      } else {
        go(address, from: result?.provider, submitted: !address.link, trigger: fromItem ? .item : .command)
      }
    case .removeExtension(let id, let trash):
      guard let settings = directory.host(visibleCommand?.id) as? SettingsCommand else { return true }
      do {
        if let address = try settings.removeExtension(id, trash: trash) { go(address) }
      } catch {
        reportActionProblem(error.localizedDescription)
      }
    case .restoreExtension(let id):
      (directory.host(visibleCommand?.id) as? SettingsCommand)?.restoreOriginal(id)
      commandDataChanged()
    case .save(let setting, let values):
      saveEntry(setting, values: values, from: result?.provider)
    case .showTurn:
      guard let result, result.id == background?.result.id, command == nil, input.isEmpty, !inDetail,
        arriving == nil
      else { return true }
      resumeTurn()
    case .cancelTurn:
      if let result, result.id == background?.result.id, agent.busy { agent.cancel() }
    case .dismissTurn:
      if let result, result.id == background?.result.id, !agent.busy { dismissTurn() }
    case .send(let text): send(text)
    case .ask: askAgent()
    case .detail(let markdown, let action): openDetail(markdown, action: action, from: result)
    case .confirm(let content, let action):
      // The action menu can outlive the turn it offered to cancel.
      if case .cancelTurn = action.kind, agent.turnStartedAt == nil || result?.id != background?.result.id {
        return true
      }
      let owner: Page.Owner = conversing ? .answer : command.map { .command($0.id) } ?? .host
      openConfirmation(content, owner: owner, action: action, origin: result)
      draw()
    case .decideConfirmation(let allowed):
      guard let detail = openDetails.last else { return true }
      if detail.permissionID != nil {
        decide(allowed)
        return true
      }
      guard let followOn = detail.confirmedAction else { return true }
      screen.closeDetail(over: baseTurn)
      draw()
      if allowed, !activate(followOn, from: detail.origin) {
        performOnSurface(followOn, from: detail.origin, recording: true)
      }
    case .showConfirmationDetails(let show):
      guard var detail = openDetails.last, let content = detail.page.confirmation,
        let owner = detail.page.ownedTargets.first?.owner
      else { return true }
      detail.page = Page(confirmation: content, owner: owner, showsDetails: show)
      screen.closeDetail(over: baseTurn)
      screen.open(detail)
      draw()
    case .clearAgentHistory:
      (directory.host("history") as? AgentHistory)?.clear()
      commandDataChanged()
    case .field(let name):
      if let field = control(name) {
        if field.isText {
          focusPageText(name, turn: pageTurn)
        } else {
          let next = field.steppedValue()
          if next != field.value {
            changeField(.init(name: name, value: next, phase: .commit), turn: pageTurn)
          }
        }
      }
    case .hotkey(let target?, record: false):
      store.bind(nil, to: target)
      commandDataChanged()
    case .checkForUpdates:
      surface?.perform(.hide)
      surface?.perform(.checkForUpdates)
    case .dismissNotice:
      guard let result, result == rootNotice else { return true }
      dismissedNotices.insert(result.row.id)
      rootNotice = nil
      resetSelection()
      sizeList(now: true)
      publish()
    case .open, .reveal:
      if let refusal = OpenPolicy.refusal(action) {
        actionProblem = refusal
        return true
      }
      return false
    case .copy, .paste, .clip, .hotkey, .loginItems: return false
    }
    return true
  }
  private func saveEntry(_ setting: String, values: [String: String], from id: String?) {
    guard let owner = id.flatMap({ extensions.commands[$0] }),
      directory.isAvailable(owner.id, in: configuration),
      let list = owner.manifest.settings.lazy.compactMap(\.list).first(where: { $0.name == setting })
    else {
      reportActionProblem("Save must name a list declared by its own extension.")
      return
    }
    let missing = list.missingHidden(values)
    guard missing.isEmpty else {
      reportActionProblem("Save is missing \(missing.joined(separator: ", ")).")
      return
    }
    guard !answering else { return reportAnswering() }
    let folder = owner.folder.lastPathComponent
    let showForm = { [self] in
      go(SettingsCommand.listAddress(folder, setting))
      go(SettingsCommand.entryAddress(folder, list, values: values))
    }
    if let surface, !surface.isShown {
      surface.show(arriving: showForm)
    } else {
      showForm()
    }
  }
  /// Only searchable names can benefit from learning. Pattern rows and failures can contain secrets.
  func record(_ result: Result) {
    if command?.shown.view.layout == .grid, command?.id == result.provider,
      extensions.commands[result.provider]?.manifest.recentItems == true
    {
      history.record("grid:" + result.id, input: "")
      return
    }
    guard command == nil, result.patternInput == nil,
      !result.provider.hasPrefix("extension:") || result.rootExtensionRow != nil,
      result.provider != Self.noticeProvider
    else { return }
    history.record(result.id, input: result.keywordArgument?.keyword ?? input)
  }
  /// Hides the panel's screens: what was over them, a switch and the work of the screen shown end. A
  /// conversation stays with its follow-up. Drafts and system handoffs keep the command visit and back
  /// stack, whose turns identify their scroll positions. Other dismissals return to an empty root.
  func dismiss(now: Date = Date(), keepingCommand: Bool = false) {
    finishFieldStep()
    let keepsDraft = keepsDraftOnHide
    if !keepsDraft { finishPageText() }
    overlay = nil
    revealedRootList = false
    if !keepingCommand, !keepsDraft {
      screen.startSelectionOver()
      base.startSelectionOver()
    }
    // The root's draft stays under an empty question that is kept, for Escape to find; it goes with the
    // question's expiry (`reopen`).
    if !returnsOnEscape { base.fields = [:] }
    focusTarget = nil
    agent.hidden(now: now)
    stopArriving()
    // Hiding stops a running command, also under a conversation.
    cancelWork()
    if conversing || keepingCommand || keepsDraft { return }
    // A previous selection or cancellation prompt must not take Return on the next visit.
    if hasBackgroundTurn { return showHome() }
    backSteps.removeAll()
    command = nil
    stopReading()
    input = ""
    sizeList(now: true)
  }
  /// The panel shows again. A conversation or empty question kept past its time is gone, and the root
  /// starts over.
  func reopen(now: Date, availableUpdate: String?) {
    if !hasBackgroundTurn, agent.reopen(now: now, retention: configuration.agent.answerRetention) {
      cancelWork()
      conversation = nil
      base.fields = [:]
      base.startSelectionOver()
      backSteps.removeAll()
      command = nil
      input = ""
    }
    store.refreshAgentInstallation()
    store.refreshSelectedSignIn(now: now)
    let update = availableUpdate.map {
      Result(
        provider: Self.noticeProvider,
        row: Row(
          id: "update", title: "Update Wicket to \($0)", subtitle: "Return shows what’s new",
          icon: "arrow.down.circle", actions: [RowAction(.checkForUpdates), RowAction(.dismissNotice)]))
    }
    let notice = update.flatMap { dismissedNotices.contains($0.row.id) ? nil : $0 }
    let selectingSetup = command == nil && !conversing && selection == nil && rootSetup != nil
    guard notice != rootNotice || selectingSetup else { return }
    rootNotice = notice
    // A Return made before the notice appeared must never answer it.
    pendingReturn = nil
    if command == nil, !conversing {
      resetSelection()
      sizeList(now: true)
      publish()
    }
  }
  /// Resume a draft on the view it was made on.
  func refreshOnReopen() {
    if keepsDraftOnHide { draw() } else { refresh() }
  }
  /// Quitting: the work of the screens stops, and the agent's screen ends before its session does.
  func finish() {
    cancelWork()
    defer { stopReading() }
    guard conversing || hasBackgroundTurn else { return }
    background = nil
    closeConversation()
    draw()
  }
  func escape() -> Bool {
    if openDetails.last?.permissionID != nil {
      decide(false)
      return true
    }
    if formAction != nil, overlay == nil, arriving == nil, !inDetail {
      pageTextEdit = nil
      actionProblem = nil
    } else if pageTextEdit != nil {
      pageTextEdit = nil
      draw()
      return true
    }
    focusTarget = nil
    if overlay != nil {
      closeActions()
      return true
    }
    // Escape while a command is being entered stays where it was, and its request stops; a way back is
    // already on its way.
    if let arrival = arriving {
      if !arrival.back {
        stopArriving()
        cancelWork()
        scheduleRead()
      }
      return true
    }
    // A detail goes back to where the user was on the page under it.
    if inDetail {
      screen.closeDetail(over: baseTurn)
      draw()
      return true
    }
    if returnsOnEscape {
      // Cmd+Return's empty question goes back to the screen under it as it was: nothing reruns.
      closeConversation()
      reconcileSelection()
      draw()
      return true
    }
    if conversing {
      // Only a finished conversation ends here. A permission or detail took Escape above.
      if agent.busy { backgroundTurn() } else { arrive(command, input: "", back: true) }
      return true
    }
    // A pending arrow-key step saves before the page it belongs to goes away.
    finishFieldStep()
    if restoreScreen() { return true }
    if command != nil {
      arrive(nil, input: "", back: true)
      return true
    }
    if !input.isEmpty {
      input = ""
      return true
    }
    return false
  }

  // MARK: The agent's screen

  /// The agent's screen as drawn, nil while it is not open.
  var agentScreen: AgentPresentation? {
    conversation.map {
      AgentPresentation(agent, $0, actionProblem: actionProblem)
    }
  }
  /// Hotkeys and external links leave a foreground turn in place.
  var answering: Bool { conversing && agent.busy }
  private static let stillAnswering = "The agent is still answering. Try again when it's done."
  func reportAnswering() { reportActionProblem(Self.stillAnswering) }
  /// A long question's header shows all of it, or two lines again.
  func toggleQuestion() {
    conversation?.expanded.toggle()
    draw()
  }
  private var permissionReturnBlocked = false
  /// An edit means the next Return was intended for the input. Keep the row visible until the user
  /// picks again or explicitly answers the review.
  @discardableResult func refusePermissionEdit() -> Bool {
    guard openDetails.last?.permissionID != nil else { return false }
    if !permissionReturnBlocked {
      permissionReturnBlocked = true
      surface?.present(.selection, presentation)
    }
    return true
  }
  /// Answers the permission the card asks about.
  func decide(_ allow: Bool) {
    guard let id = openDetails.last?.permissionID, id == agent.permissions.first?.id else { return }
    agent.decide(allow)
  }
  /// Cancel belongs to the foreground turn. The launcher row asks for confirmation instead.
  func cancelTurn() {
    guard arriving == nil else { return }
    if answering {
      // Permission keys stay with the prompt. Explicit cancellation still settles every request.
      if !inDetail || openDetails.last?.permissionID != nil { agent.cancel() }
    } else if !inDetail, let background, selection == background.result.id, agent.busy,
      let cancel = background.result.row.actions.last, case .confirm = cancel.kind
    {
      runRow(background.result, action: cancel)
    }
  }

  private func backgroundTurn() {
    guard let conversation else { return }
    agent.hidden()
    background = (conversation, AgentActivity(agent).result(for: agent))
    self.conversation = nil
    showHome()
  }

  /// Start from home even when the turn came from an extension. Never replay that command.
  private func showHome(initial: (id: String, view: ProviderView)? = nil) {
    command = nil
    backSteps.removeAll()
    base = Screen()
    homeRows = []
    if let initial, let row = initial.view.items.first {
      homeRows = [Result(provider: initial.id, row: row, patternInput: "")]
    }
    if initial?.view.items.isEmpty == true { base.select(Selection(touched: true, reset: false)) }
    composedInput = ""
    rootListProblem = nil
    revealedRootList = false
    actionProblem = nil
    publish(resizing: true)
    searchRoot("", initial: initial)
  }

  private func resumeTurn() {
    guard let background else { return }
    speech?.stop(.run)
    cancelWork()
    self.background = nil
    conversation = background.conversation
    agent.seen()
    agentChanged()
  }

  private func dismissTurn() {
    guard let background else { return }
    clearBackgroundTurn()
    // Never transfer Return from a removed row to its neighbor.
    if base.selection.id == background.result.id {
      base.select(Selection(touched: true, reset: false))
    }
    updateAfterTurn()
  }

  private func clearBackgroundTurn() {
    background = nil
    agent.seen()
    agent.reset()
  }

  private func updateAfterTurn() {
    if !blocksNewQuestion, actionProblem == Self.backgroundMessage { actionProblem = nil }
    guard command == nil, arriving == nil else { return draw() }
    if !input.isEmpty, !blocksNewQuestion, let output = search.enableAgent(for: input) {
      // Restoring Ask must not move Return away from an already visible result.
      if let id = base.selection.id, !base.selection.touched, output.results.first?.id != id {
        base.select(Selection(id: id, touched: true, reset: false))
      }
      show(output)
    } else {
      publish(resizing: true)
    }
  }

  private static let backgroundMessage = "Open the current turn in search before starting another."
  private func reportBackgroundTurn() { reportActionProblem(Self.backgroundMessage) }
  /// Who Return asks: a draft goes to the agent configured now, since settings apply when it is sent.
  var askingName: String { agent.question.isEmpty ? configuration.agent.agent.title : agent.agentName }
  /// Goes to a conversation that `start` begins: what was over the screen, a switch on its way and the
  /// screen's work end, and the agent's screen opens with an empty input. Ending it refreshes the screen
  /// under it, and the root's draft is gone.
  private func converse(_ start: () -> Void) {
    finishPageText()
    overlay = nil
    stopArriving()
    cancelWork()
    base.fields = [:]
    conversation = AgentScreen(back: .refresh)
    start()
    // A run with no turn to reopen leaves nothing to show.
    if !agent.active { conversation = nil }
    clearSelection()
    input = ""
  }
  func send(_ text: String? = nil) {
    guard !blocksNewQuestion else { return reportBackgroundTurn() }
    let text = text ?? input
    guard !agent.busy, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    guard canFollowUp() else { return }
    send(text, settings: questionSettings())
  }

  /// A follow-up goes to the agent configured now. A run of another agent reopened from Agent History is
  /// only shown, since no other agent can resume its session: the attempt says so and keeps the draft.
  /// An agent that isn't ready opens its settings.
  private func canFollowUp() -> Bool {
    if conversing, let reopened = agent.reopened, reopened != configuration.agent.agent {
      reportActionProblem(Self.viewOnly(reopened))
      return false
    }
    if !agentConnected { openAgentSettings() }
    return agentConnected
  }
  private static func viewOnly(_ agent: AgentID) -> String {
    "View only. Switch to \(agent.title) in Settings to follow up."
  }

  private func send(_ text: String, settings: AgentConfiguration) {
    if hasBackgroundTurn { clearBackgroundTurn() }
    // Only a new conversation asked from an extension's command learns what it showed.
    let context =
      conversing
      ? (agent.question.isEmpty ? revealContext : nil)
      : command?.agentContext(typed: !agentOwnsCommandInput)
    converse {
      agent.ask(text, context: context?.text, from: context?.name, settings: settings)
    }
  }
  /// What a question goes with: the agent settings at the Text size.
  private func questionSettings() -> AgentConfiguration {
    var settings = configuration.agent
    settings.textSize = configuration.textSize
    return settings
  }
  private func restore(_ run: AgentHistory.Run) {
    let notice = run.agent == configuration.agent.agent ? nil : Self.viewOnly(run.agent)
    converse { agent.restore(run, settings: questionSettings(), notice: notice) }
  }
  /// Cmd+Return: asks what is typed. With nothing typed it opens an empty question about what is on
  /// screen, which Escape leaves for exactly that screen again.
  func askAgent() {
    guard !confirming, !conversing || arriving?.back != true else { return }
    guard !blocksNewQuestion else { return reportBackgroundTurn() }
    let sends = formAction == nil && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    if sends {
      guard canFollowUp() else { return }
    } else if !agentConnected {
      return openAgentSettings()
    }
    finishFieldStep()
    finishPageText()
    closeActions()
    if sends {
      guard !agent.busy else { return }
      return send(input, settings: questionSettings())
    }
    guard !conversing else { return }
    if hasBackgroundTurn { clearBackgroundTurn() }
    // A switch still on its way is called off with its request, which would otherwise answer into the
    // screen under the question. That screen's own work already stopped when the switch began.
    if arriving != nil {
      stopArriving()
      cancelWork()
    }
    pendingReturn = nil
    conversation = AgentScreen(back: .reveal(command?.agentContext(typed: false)))
    agent.open(settings: configuration.agent)
    clearSelection()
    input = ""
  }
  private func openAgentSettings(holding: Bool = true) {
    go(SettingsCommand.address("agent", keepingPrevious: true), holding: holding)
  }
  /// Escape leaves the empty question for the screen under it, as Cmd+Return found it.
  var returnsOnEscape: Bool {
    if case .reveal = conversation?.back { true } else { false }
  }
  /// What the empty question's first question tells the agent the screen under it showed.
  private var revealContext: AgentContext? {
    if case .reveal(let context) = conversation?.back { context } else { nil }
  }
  /// The extension whose view Cmd+Return would send with the question, for the footer and placeholder.
  var askingAbout: String? {
    if confirming { return nil }
    if conversing { return agent.question.isEmpty ? revealContext?.name : nil }
    return command?.asksAbout(
      typed: !agentOwnsCommandInput && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
  }
  /// Fills the input without sending. This drafts a follow-up in an open conversation unless a fresh
  /// one was requested. An empty conversation opens over the root for a new question.
  func fill(_ text: String, newConversation: Bool = false) {
    guard !hasBackgroundTurn else { return reportBackgroundTurn() }
    // The text is the input now: dictation, which would write over it, stops first.
    speech?.stop(.edit)
    if newConversation || !conversing {
      converse {
        command = nil
        agent.open(settings: configuration.agent)
      }
    }
    editInput(text)
  }

  // MARK: Hotkeys

  /// What a row's hotkey is bound to (`CommandDirectory.hotkeyTarget`).
  func hotkeyTarget(of result: Result) -> HotkeyTarget? {
    directory.hotkeyTarget(of: result, atRoot: command == nil)
  }
  /// The hotkey a row shows at its trailing edge.
  func hotkey(of result: Result) -> Shortcut? {
    guard !configuration.hotkeys.isEmpty, let target = hotkeyTarget(of: result) else { return nil }
    return configuration.hotkeys.first { $0.target == target }?.keys
  }
  /// A background run, from a row or a hotkey: the panel hides at once, then the program runs the
  /// action on its own, so nothing the user does in the panel meanwhile stops it. It never pushes.
  /// A clean exit with nothing to show is the end. A failure or a view with a body or items shows on its
  /// command, as if Return had run it, without running again; while the panel is up, or over a
  /// conversation kept for when it shows, it is one line instead, so the screen the user is on stays. An
  /// address without an enabled program to run is followed as usual, which says why.
  func runInBackground(
    _ address: Address, from origin: String?, pressed hotkey: HotkeyTarget? = nil, fromItem: Bool = false
  ) {
    let own = origin.flatMap { directory.isCommand($0) ? $0 : nil }
    // Followed in the foreground instead, the address replaces the screen like any other.
    var foreground = address
    foreground.keepsPreviousScreen = false
    guard let id = address.extensionName == nil ? own : address.targetID,
      let program = extensions.commands[id], program.manifest.command != nil,
      let behavior = directory.behavior(of: id),
      directory.isAvailable(id, in: configuration)
    else {
      return open(foreground, from: origin, submitted: true, pressed: hotkey)
    }
    if !keepsDraftOnHide || id == visibleCommand?.id { finishPageText() }
    if let visibleCommand, visibleCommand.id == id, visibleCommand.visit == calendarPermissionVisit { return }
    var state = commandState(for: behavior, itemHotkey: hotkey?.item != nil)
    if let invalid = state.enter(address, submitted: true) {
      return rejectField(invalid, in: state)
    }
    if state.promptedRun != nil {
      return open(foreground, from: origin, submitted: true, pressed: hotkey)
    }
    let request = state.request().provider
    let answer: ExtensionHost.Work
    let trigger: RuntimeRecord.Trigger = hotkey != nil ? .hotkey : fromItem ? .item : .backgroundRun
    switch extensions.dispatch(program, request: request, trigger: trigger) {
    case .view(let view): answer = { view }
    case .program(let work): answer = work
    case .gate(let gate):
      // Show the gate before hiding: the user is waiting for an effect.
      let present = { [self] in
        let ask = shouldRequestCalendarAccess(for: gate, in: state)
        if conversing, !ask {
          if arriving != nil {
            stopArriving()
            cancelWork()
          }
          let rows = gate.items.map { Result(provider: "actions", row: $0) }
          showActions(ActionPresentation(title: program.manifest.name, rows: rows, source: nil))
        } else {
          stopArriving()
          cancelWork()
          arriving = Arrival(command: state, input: nil)
          let submitted = state.request()
          target?.begin(submitted)
          if ask {
            let retry = Address(id: id, input: request.input, fields: request.fields)
            requestCalendarAccess { navigator in
              navigator.go(retry)
            }
          }
          accept(.view(gate), for: submitted, turn: UUID().uuidString, remembered: true)
        }
      }
      if let surface, !surface.isShown { surface.show(arriving: present) } else { present() }
      return
    }
    if surface?.isShown == true { surface?.perform(.hide) }
    let run = UUID()
    backgroundRuns[run] = Task { [weak self] in
      var outcome: CommandOutcome?
      var line = ""
      do {
        // Nil: the action printed nothing, which is the end.
        if let view = try await answer() {
          outcome = .view(view)
          line =
            view.items.first.map { [$0.title, $0.subtitle].compactMap { $0 }.joined(separator: ": ") }
            ?? view.body.map { $0.prefix { $0 != "\n" }.trimmingCharacters(in: ["#", " "]) } ?? ""
        }
      } catch is CancellationError {
      } catch {
        outcome = .problem(program.report(request, error: error), summary: error.localizedDescription)
        line = String(error.localizedDescription.prefix { $0 != "\n" })
      }
      guard let self else { return }
      backgroundRuns[run] = nil
      guard let outcome else { return }
      if case .view(let view) = outcome, let save = view.save {
        saveEntry(save.setting, values: save.values, from: id)
        return
      }
      let problem = "\(program.manifest.name): \(line)"
      guard surface?.isShown == false else {
        actionProblem = problem
        return
      }
      surface?.show { [self] in
        if conversing {
          actionProblem = problem
        } else {
          adopt(program, request: request, outcome: outcome, focus: address.focus)
        }
      }
    }
  }
  /// macOS can borrow key focus while asking for access.
  private(set) var requestingPermission = false
  private struct CalendarPermissionRequest {
    let visit: UUID
    let retry: (Navigator) -> Void
  }
  private var calendarPermissionRequest: CalendarPermissionRequest?
  private var calendarPermissionVisit: UUID? { calendarPermissionRequest?.visit }
  private var enabledPermissions: Set<Permission> = []
  @ObservationIgnored private var permissionTask: Task<Void, Never>?

  private func shouldRequestCalendarAccess(for gate: ProviderView, in state: CommandScreen) -> Bool {
    surface?.isShown == true && calendarPermissionVisit == nil && !state.requestedCalendarAccess
      && !enabledPermissions.contains(.calendar)
      && gate.items.contains { $0.permission == .calendar }
      && extensions.permissions.status(.calendar) == .askable
  }

  private func requestCalendarAccess(then retry: @escaping (Navigator) -> Void) {
    guard let visit = target?.visit else { return }
    target?.requestedCalendarAccess = true
    calendarPermissionRequest = .init(visit: visit, retry: retry)
    schedulePermissionRequests()
  }

  func requestPermissionsOnEnable(_ permissions: [Permission]) {
    enabledPermissions.formUnion(permissions)
    schedulePermissionRequests()
  }

  /// Let the panel commit the action or present the gate before macOS can take focus.
  private func schedulePermissionRequests() {
    guard permissionTask == nil else { return }
    permissionTask = Task { [weak self] in
      guard let self else { return }
      defer { permissionTask = nil }
      // Calendar has a completion. Ask for it before the Accessibility prompt, which returns immediately.
      let order: [Permission] = [.calendar, .accessibility]
      while true {
        if let request = calendarPermissionRequest {
          await completeCalendarPermissionRequest(request)
        } else if let permission = order.first(where: enabledPermissions.contains) {
          let status = extensions.permissions.status(permission)
          if permission == .calendar, status == .askable {
            let visit = visibleCommand?.visit
            await askForPermission(.calendar)
            refreshGrantedCalendarGate()
            if surface?.isShown == true, visibleCommand?.visit == visit { surface?.perform(.restoreFocus) }
          } else if permission == .accessibility, status != .granted {
            await askForPermission(.accessibility)
          }
          enabledPermissions.remove(permission)
        } else {
          return
        }
      }
    }
  }

  private func askForPermission(_ permission: Permission) async {
    requestingPermission = true
    defer { requestingPermission = false }
    switch permission {
    case .calendar:
      await extensions.permissions.request(.calendar)
      extensions.runtime?.refreshPermissions(extensions.permissions)
    case .accessibility:
      extensions.permissions.prepareAccessibility()
      // The AX API returns before the system has had a chance to move focus to its prompt.
      try? await Task.sleep(for: .milliseconds(500))
    }
  }

  private func completeCalendarPermissionRequest(_ request: CalendarPermissionRequest) async {
    func stillHere() -> Bool {
      surface?.isShown == true && arriving == nil && visibleCommand?.visit == request.visit
    }
    let asks = stillHere() && extensions.permissions.status(.calendar) == .askable
    if asks {
      await askForPermission(.calendar)
      enabledPermissions.remove(.calendar)
    }
    calendarPermissionRequest = nil
    // Only the visit that asked can retry its original request.
    if stillHere() {
      request.retry(self)
      if asks, surface?.isShown == true { surface?.perform(.restoreFocus) }
    } else if surface?.isShown == true, visibleCommand?.visit == request.visit {
      draw()
    } else {
      refreshGrantedCalendarGate()
    }
  }

  private func refreshGrantedCalendarGate() {
    if surface?.isShown == true, arriving == nil, let state = visibleCommand, state.showsPermissionGate,
      state.shown.view.items.contains(where: { $0.permission == .calendar }),
      extensions.permissions.status(.calendar) == .granted
    {
      refresh(grantedPermission: true)
    }
  }

  @ObservationIgnored private var backgroundRuns: [UUID: Task<Void, Never>] = [:]
  /// What a background run answered shows on its command as if Return had run it there, and nothing runs again.
  private func adopt(
    _ program: ExtensionCommand, request: ProviderRequest, outcome: CommandOutcome, focus: String?
  ) {
    guard let behavior = directory.behavior(of: program.id) else { return }
    stopArriving()
    cancelWork()
    var state = CommandScreen(behavior)
    state.enter(Address(input: request.input, fields: request.fields, focus: focus), submitted: false)
    let shown = CommandScreenRequest(
      input: request.input, fields: request.fields, action: request.action, cause: .submission)
    state.begin(shown)
    // An arrival sets the input without a rerun. It keeps the request's own argument: the field's
    // one-line display would replace a multi-line one on retry.
    arriving = Arrival(command: state, input: nil)
    accept(outcome, for: shown, turn: UUID().uuidString, remembered: true)
  }
}

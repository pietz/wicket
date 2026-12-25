import Foundation

/// What the navigator asks of the panel it shows in (`PaletteController`): drawing what it committed, in
/// the same turn, so the native frame and the content change together, and handling system effects.
@MainActor protocol PaletteSurface: AnyObject {
  /// Draws `presentation`, which `change` says what changed in.
  func present(_ change: PaletteChange, _ presentation: PalettePresentation)
  /// Whether the panel is up: a background run that finds something to show opens it on that only while not.
  var isShown: Bool { get }
  /// The grid the layout placed on this page.
  func tileGrid(containing target: String, turn: String) -> PageTileGrid?
  /// Shows the hidden panel without listening, on what `arriving` commits: it runs once a kept conversation
  /// that ran out has ended and before anything is drawn, so the screen left behind never shows first.
  func show(arriving: @escaping () -> Void)
  /// Reports whether the effect succeeded or was accepted for asynchronous completion.
  @discardableResult func perform(_ effect: PaletteEffect) -> Bool
}
enum PaletteChange: Equatable {
  /// What the screens show: the panel renders the page and sizes itself at once.
  case content
  /// Only what is selected: the page paints it at once, and beside a list the selected item's detail
  /// shows, without waiting for the next render.
  case selection
}
/// What leaves the screens.
enum PaletteEffect: Equatable {
  /// What Return, a button or a menu item chose that is not the screens': a copy, paste, open or reveal,
  /// or recording a hotkey (`Navigator.activate`), and the row it came from.
  case run(RowAction, from: Result?)
  /// A background run starts (`Navigator.runInBackground`): the panel hides, as the user hiding it would.
  case hide
  /// Return the keyboard to the panel after macOS consent.
  case restoreFocus
  /// Ask the updater to show its window after the panel has hidden.
  case checkForUpdates
}

/// A command can apply its preview to the surface as part of the same presentation as its controls.
struct PaletteSurfaceStyle: Equatable, Sendable {
  let opacity: Double
}

/// What the panel shows, as the navigator committed it in one step: the card's content and selection,
/// what its height depends on, and the placeholder and footer hints that go with them. The view draws it
/// and the native frame is sized from it (`PaletteLayout.cardHeight`), so both take the same values in
/// the same turn. What is typed into the input and the slots is the fields' own, read as it is.
struct PalettePresentation: Equatable {
  var showsCard = true
  var footerProblem: String?
  var rootResultsProblem: String?
  var footerMessage: String? { footerProblem ?? rootResultsProblem }
  var voiceStatus: String?
  var hidesSearch = false
  var pillStatus: String? { showsCard ? nil : voiceStatus ?? footerMessage }
  /// What the arrow keys walk: the action panel's rows, the page's targets, else the list.
  var rows: [Result] = []
  var selection: String?
  /// What Return runs, from the row it belongs to (`Navigator.selected`).
  var selected: Result?
  /// The rows the list card is sized for (`Navigator.sizedRows`), and their height at the text size.
  var sizedRows = 1
  var rowHeight = Configuration.TextSize.medium.rowHeight
  var preview: Preview?
  struct Preview: Equatable {
    let page: Page
    let turn: String
    /// Neighboring items' pictures, prepared ahead of an arrow key.
    let nearbyPictures: [URL]
  }
  /// How the rows of a view with a `layout` are placed, and the choice field above them.
  var collection: CollectionLayout?
  var collectionChoice: Page.Control?
  /// A grid's cells have no captions, so the footer names the selected one.
  var gridTitle: String? { collection?.isGrid == true ? selected?.row.title.singleLineInput : nil }
  /// The title of the action panel; nil while it is closed.
  var actionsTitle: String?
  var actionsSource: Result?
  var showsFooter: Bool {
    actionsTitle == nil || voiceStatus != nil || footerMessage != nil || agent?.busy == true
      || agent?.footer.isEmpty == false
  }
  /// The agent's screen, nil while another one shows.
  var agent: AgentPresentation?
  var headerHeight: CGFloat = 32
  var waitingForAnswer: Bool {
    guard let agent else { return false }
    return agent.working && !agent.question.isEmpty && agent.permission == nil && agent.problem == nil
      && !inDetail && actionsTitle == nil
  }
  var showsTurnOrb: Bool {
    guard let agent, agent.turnStartedAt != nil else { return false }
    if agent.working { return waitingForAnswer }
    return agent.permission == nil && !inDetail && actionsTitle == nil
  }
  /// Only replace the header action when both routes open the same URL.
  var hasInlineViewLink: Bool {
    guard let link = page?.inlineLink, viewActions.count == 1, let action = viewActions.first else {
      return false
    }
    return action.kind == .open(link.url) && action.tone == nil
  }
  var inlinePageReturn: String? {
    guard let link = page?.inlineLink, returnLabel != nil, !returnAsksAgent,
      let selected, selected.row.actions.first?.kind == .open(link.url),
      selectedTarget == link.target || hasInlineViewLink && selected == viewRow
    else { return nil }
    return link.target
  }
  var showsActionsShortcutInHeader: Bool {
    viewActions.count > 1 && viewRow != nil && selectedTarget == nil && offersActions
  }
  var permissionPending: Bool { actionsTitle == nil && agent?.permission != nil }
  /// The open command: its id, name, failure, whether it is running and has for long enough to say so
  /// (`Navigator.showsBusy`), and its view's own actions.
  var command: String?
  var commandName: String?
  var viewTitle: String?
  var commandPlaceholder: String?
  var problem: String?
  var waitingForRows = false
  /// An automatic refresh drew the list, so it stays where the user scrolled it.
  var refreshed = false
  var showsBusy = false
  var viewActions: [RowAction] = []
  var viewRow: Result?
  /// The page shown, its turn and its selected target.
  var page: Page?
  var pageTurn = ""
  var inDetail = false
  var selectedTarget: String?
  var focusedPageField: String?
  var offersActions = false
  var returnsOnEscape = false
  var agentConnected = false
  var searchPlaceholder: String { agentConnected ? "Search or ask anything…" : "Search…" }
  var askingAbout: String?
  var returnAsksAgent = false
  var askingName = ""
  var returnLabel: String?
  /// Only move the Return hint when it belongs to a visible, full-width search result.
  /// Forms, menus, long action names and busy states keep the footer available.
  var inlineReturnLabel: String? {
    guard command == nil, actionsTitle == nil, agent == nil, page == nil, preview == nil,
      !returnAsksAgent, let selected, selected.id == selection,
      selected.row.actions.first != nil, selected.row.status == nil,
      let returnLabel, !returnLabel.isEmpty, returnLabel.utf8.count <= 20,
      !returnLabel.contains(where: \.isNewline)
    else { return nil }
    return returnLabel
  }

  var surfaceStyle: PaletteSurfaceStyle?
}

extension Navigator {
  /// The screens as the panel draws them now.
  var presentation: PalettePresentation {
    PalettePresentation(
      showsCard: showsCard, footerProblem: footerProblem(),
      rootResultsProblem: rootResultsProblem,
      voiceStatus: speech?.status, hidesSearch: hidesSearch,
      rows: results, selection: selection, selected: selected, sizedRows: sizedRows,
      rowHeight: configuration.textSize.rowHeight, preview: preview,
      collection: collection, collectionChoice: collectionChoice,
      actionsTitle: actionsTitle, actionsSource: actionsSource, agent: agentScreen,
      headerHeight: conversationHeaderHeight,
      command: command?.id, commandName: commandName,
      viewTitle: viewTitle,
      commandPlaceholder: commandPlaceholder, problem: command?.problem,
      waitingForRows: command?.busy == true && command?.refreshing != true || awaitsPattern,
      refreshed: visibleCommand?.refreshed == true,
      showsBusy: showsBusy, viewActions: command?.headerActions ?? [],
      viewRow: viewRow,
      page: pageForPresentation, pageTurn: pageTurn, inDetail: inDetail, selectedTarget: selectedTarget,
      focusedPageField: focusedPageField,
      offersActions: offersActions, returnsOnEscape: returnsOnEscape, agentConnected: agentConnected,
      askingAbout: askingAbout,
      returnAsksAgent: returnAsksAgent, askingName: askingName,
      returnLabel: returnPlan() == .refuse ? nil : returnAction?.label,
      surfaceStyle: visibleCommand?.shown.view.surfaceStyle)
  }
}

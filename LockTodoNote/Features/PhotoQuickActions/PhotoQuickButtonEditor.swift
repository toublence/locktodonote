import PhotosUI
import SwiftUI
import UIKit
import LockTodoNoteShared

/// One screen for everything about a button: photo, name, todo and action.
struct PhotoQuickButtonEditor: View {
    let isNew: Bool
    let onPhotoCreated: (String) -> Void
    let onDone: (PhotoQuickActionButton) -> Void

    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var cardStore: CardStore
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var ads: AdService
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var button: PhotoQuickActionButton
    @State private var photoItem: PhotosPickerItem?
    @State private var cropSource: CropSource?
    @State private var errorMessage: String?
    @State private var paywallRequest: PaywallRequest?
    /// nil until the person taps More/Less; then their choice wins.
    @State private var showsAllIcons: Bool?

    private var hasPro: Bool { purchases.canUsePhotoQuickActionsPro }

    private struct CropSource: Identifiable {
        let id = UUID()
        let image: UIImage
    }

    init(
        button: PhotoQuickActionButton,
        isNew: Bool,
        onPhotoCreated: @escaping (String) -> Void,
        onDone: @escaping (PhotoQuickActionButton) -> Void
    ) {
        _button = State(initialValue: button)
        self.isNew = isNew
        self.onPhotoCreated = onPhotoCreated
        self.onDone = onDone
    }

    var body: some View {
        NavigationStack {
            Form {
                photoSection
                nameSection
                actionSection
                goalSection
                reminderSection
            }
            .navigationTitle(isNew
                ? bilingualString(korean: "버튼 추가", english: "New button")
                : bilingualString(korean: "버튼 편집", english: "Edit button"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(appString(localized: "common.cancel", defaultValue: "Cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(appString(localized: "common.done", defaultValue: "Done")) { finish() }
                        .fontWeight(.semibold)
                        .disabled(trimmedTitle.isEmpty)
                        .accessibilityIdentifier("photoQuick.editor.done")
                }
            }
            .onChange(of: photoItem) { item in
                guard let item else { return }
                ads.setPhotoPickerActive(true)
                Task { await loadPhoto(item) }
            }
            .fullScreenCover(item: $cropSource) { source in
                PhotoCircleCropView(image: source.image) { cropRect in
                    savePhoto(source.image, cropRect: cropRect)
                    cropSource = nil
                    ads.setPhotoPickerActive(false)
                } onCancel: {
                    cropSource = nil
                    ads.setPhotoPickerActive(false)
                }
            }
            .sheet(item: $paywallRequest) { request in
                PaywallView(source: request.source)
                    .environment(\.palette, palette)
            }
            .alert(errorMessage ?? "", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button(appString(localized: "common.ok", defaultValue: "OK")) { errorMessage = nil }
            }
        }
    }

    private var trimmedTitle: String {
        button.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Photo / icon

    /// Twelve everyday icons; More adds the rest, category by category.
    private var iconPicker: some View {
        let isOpen = showsAllIcons
            ?? !PhotoQuickIcons.featured.contains { $0.symbol == button.symbolName }
        return VStack(spacing: 14) {
            iconGrid(PhotoQuickIcons.featured)
            if isOpen {
                ForEach(PhotoQuickIcons.groups, id: \.english) { group in
                    let rest = group.icons.filter { icon in
                        !PhotoQuickIcons.featured.contains { $0.symbol == icon.symbol }
                    }
                    if !rest.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Divider()
                            Text(bilingualString(korean: group.korean, english: group.english))
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(palette.textSecondary)
                            iconGrid(rest)
                        }
                    }
                }
            }
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showsAllIcons = !isOpen }
            } label: {
                HStack(spacing: 4) {
                    Text(isOpen
                         ? bilingualString(korean: "접기", english: "Less")
                         : bilingualString(korean: "더보기", english: "More"))
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.bold))
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.accent)
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    /// Not lazy: inside a List row a LazyVGrid can leave a tall row blank.
    private func iconGrid(_ icons: [PhotoQuickIcon]) -> some View {
        let rows = stride(from: 0, to: icons.count, by: 6).map { Array(icons[$0..<min($0 + 6, icons.count)]) }
        return Grid(horizontalSpacing: 8, verticalSpacing: 10) {
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    ForEach(0..<6, id: \.self) { column in
                        if column < rows[index].count {
                            iconChoice(rows[index][column])
                        } else {
                            Color.clear.frame(width: 44, height: 44)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func iconChoice(_ icon: PhotoQuickIcon) -> some View {
        let tint = Color(photoQuickRGB: icon.rgb)
        let isSelected = icon.symbol == button.symbolName
        return Button {
            button.symbolName = icon.symbol
        } label: {
            Image(systemName: icon.symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(isSelected ? Color.white : tint)
                .frame(width: 44, height: 44)
                .background(isSelected ? tint : tint.opacity(0.15), in: Circle())
                .overlay(Circle().stroke(tint, lineWidth: isSelected ? 3 : 0).padding(-4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(icon.symbol)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var photoSection: some View {
        Section {
            VStack(spacing: 14) {
                PhotoQuickAvatarView(
                    fileName: button.photoFileName, symbolName: button.symbolName, size: 104,
                    appGroup: environment.appGroup, background: palette.surfaceSoft, foreground: palette.textPrimary
                )
                .overlay(Circle().stroke(palette.border, lineWidth: 1))
                HStack(spacing: 10) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        Label(
                            button.photoFileName == nil
                                ? bilingualString(korean: "사진 선택", english: "Choose photo")
                                : bilingualString(korean: "사진 변경", english: "Change photo"),
                            systemImage: "photo.on.rectangle"
                        )
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        ads.setPhotoPickerActive(true)
                    })
                    .buttonStyle(.borderedProminent)
                    if button.photoFileName != nil {
                        Button(role: .destructive) {
                            button.photoFileName = nil
                        } label: {
                            Label(bilingualString(korean: "사진 제거", english: "Remove"), systemImage: "trash")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                // Text only, so each button is exactly as wide as its words.
                .labelStyle(.titleOnly)
                .fixedSize()
                iconPicker
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        } header: {
            Text(bilingualString(korean: "사진 또는 아이콘", english: "Photo or icon"))
        } footer: {
            Text(bilingualString(
                korean: "사진이 없으면 선택한 아이콘이 표시돼요.",
                english: "Without a photo, the selected icon is shown."
            ))
        }
    }

    private var nameSection: some View {
        Section(bilingualString(korean: "이름", english: "Name")) {
            TextField(bilingualString(korean: "예: 독서, 분유", english: "e.g. Reading"), text: $button.title)
                .onChange(of: button.title) { value in
                    if value.count > PhotoQuickActionButton.maxTitleLength {
                        button.title = String(value.prefix(PhotoQuickActionButton.maxTitleLength))
                    }
                }
                .accessibilityIdentifier("photoQuick.editor.title")
        }
    }

    // MARK: Action

    private var actionSection: some View {
        Section {
            Picker(bilingualString(korean: "사진을 누르면", english: "When tapped"), selection: Binding(
                get: { hasPro ? button.mode : .instantComplete },
                set: { newMode in
                    if newMode == .timerRecord && !hasPro {
                        paywallRequest = PaywallRequest(source: "photo_quick_action_timer")
                        return
                    }
                    button.mode = newMode
                }
            )) {
                Text(PhotoQuickActionsCopy.instantModeName).tag(PhotoQuickActionMode.instantComplete)
                Text(hasPro
                     ? PhotoQuickActionsCopy.timerModeName
                     : "\(PhotoQuickActionsCopy.timerModeName) · Pro").tag(PhotoQuickActionMode.timerRecord)
            }
            .pickerStyle(.segmented)
        } header: {
            Text(bilingualString(korean: "사진을 누르면", english: "When tapped"))
        } footer: {
            Text(button.mode == .timerRecord && hasPro
                ? bilingualString(
                    korean: "누르면 시간을 재기 시작해요. 잠금화면에서 '종료'를 누르면 걸린 시간이 기록돼요. 타이머는 한 번에 하나만 돌아가요.\n예: 독서, 낮잠, 운동",
                    english: "A tap starts timing. Tap Stop on the Lock Screen and the time is logged. One timer runs at a time.\ne.g. reading, nap, workout")
                : bilingualString(
                    korean: "누를 때마다 지금 시각이 한 줄씩 기록돼요. 하루에 여러 번 눌러도 돼요.\n예: 분유, 물 마시기, 약 먹기",
                    english: "Every tap logs the current time. Tap as often as you like.\ne.g. feeding, water, medicine"))
        }
    }

    // MARK: Daily goal

    private var goalUnit: String {
        button.mode == .timerRecord
            ? bilingualString(korean: "분", english: "min")
            : bilingualString(korean: "번", english: "times")
    }

    private var goalSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { hasPro && button.dailyGoal != nil },
                set: { on in
                    if on && !hasPro {
                        paywallRequest = PaywallRequest(source: "photo_quick_action_goal")
                        return
                    }
                    button.dailyGoal = on ? (button.mode == .timerRecord ? 30 : 3) : nil
                }
            )) {
                HStack(spacing: 6) {
                    Text(bilingualString(korean: "하루 목표 정하기", english: "Set a daily goal"))
                    if !hasPro {
                        proPill
                    }
                }
            }
            if hasPro, let goal = button.dailyGoal {
                Stepper(
                    bilingualString(korean: "하루 \(goal)\(goalUnit)", english: "\(goal) \(goalUnit) a day"),
                    value: Binding(get: { goal }, set: { button.dailyGoal = $0 }),
                    in: button.mode == .timerRecord ? 5...600 : 1...50,
                    step: button.mode == .timerRecord ? 5 : 1
                )
            }
        } header: {
            Text(bilingualString(korean: "하루 목표 (선택)", english: "Daily goal (optional)"))
        } footer: {
            Text(button.dailyGoal == nil || !hasPro
                ? bilingualString(korean: "목표가 없으면 사진에 오늘 누른 횟수만 보여요.",
                                  english: "Without a goal, the photo shows how many times today.")
                : bilingualString(korean: "사진에 '오늘/목표'(예: 3/8)가 보이고, 다 채우면 초록색으로 바뀌어요.",
                                  english: "The photo shows today/goal (e.g. 3/8) and turns green when reached."))
        }
        .onChange(of: button.mode) { mode in
            // Taps and minutes are different units; start over with a sensible value.
            if hasPro, button.dailyGoal != nil { button.dailyGoal = mode == .timerRecord ? 30 : 3 }
        }
    }

    // MARK: Reminder

    private static let reminderChoices = [30, 60, 90, 120, 180, 240, 360, 480, 720, 1440]

    private var reminderSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { hasPro && button.remindAfterMinutes != nil },
                set: { on in
                    if on && !hasPro {
                        paywallRequest = PaywallRequest(source: "photo_quick_action_reminder")
                        return
                    }
                    button.remindAfterMinutes = on ? 180 : nil
                    if on {
                        let notifications = environment.notifications
                        Task { await notifications.requestAuthorization() }
                    }
                }
            )) {
                HStack(spacing: 6) {
                    Text(bilingualString(korean: "시간 지나면 알림", english: "Remind me after a while"))
                    if !hasPro {
                        proPill
                    }
                }
            }
            if hasPro, let minutes = button.remindAfterMinutes {
                Picker(bilingualString(korean: "마지막 기록 후", english: "After the last one"), selection: Binding(
                    get: { minutes }, set: { button.remindAfterMinutes = $0 }
                )) {
                    ForEach(Self.reminderChoices, id: \.self) { value in
                        Text(PhotoQuickReminderScheduler.intervalText(minutes: value, languageCode: appLanguageCode()))
                            .tag(value)
                    }
                }
            }
        } header: {
            Text(bilingualString(korean: "알림 (선택)", english: "Reminder (optional)"))
        } footer: {
            Text(reminderFooter)
        }
    }

    private var proPill: some View {
        Text(appString(localized: "template.pro", defaultValue: "Pro"))
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.accentSoft, in: Capsule())
            .foregroundStyle(palette.accent)
    }

    private var reminderFooter: String {
        guard let minutes = button.remindAfterMinutes else {
            return bilingualString(korean: "켜면 마지막으로 누른 뒤 정한 시간이 지났을 때 알려줘요.",
                                   english: "When on, you're notified once the set time has passed since the last tap.")
        }
        let interval = PhotoQuickReminderScheduler.intervalText(minutes: minutes, languageCode: appLanguageCode())
        let goalNote = button.dailyGoal == nil ? "" : bilingualString(korean: " 오늘 목표를 다 채우면 알리지 않아요.",
                                                                     english: " No reminder once today's goal is met.")
        return bilingualString(
            korean: "마지막으로 누른 뒤 \(interval)이 지나면 알려줘요. 다시 누르면 그때부터 다시 세요.",
            english: "You're notified \(interval) after the last tap. Each new tap restarts the count."
        ) + goalNote
    }

    // MARK: Photo loading

    private func loadPhoto(_ item: PhotosPickerItem) async {
        defer { photoItem = nil }
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data) else {
            ads.setPhotoPickerActive(false)
            errorMessage = appString(localized: "image.loadFailed", defaultValue: "That photo could not be loaded.")
            return
        }
        // Work on a bounded copy: the crop screen never needs full camera resolution.
        cropSource = CropSource(image: Self.downscaled(image, maxDimension: 1600))
    }

    private func savePhoto(_ image: UIImage, cropRect: CGRect) {
        do {
            let fileName = try PhotoQuickActionImageStore(store: environment.appGroup).save(image: image, cropRect: cropRect)
            onPhotoCreated(fileName)
            button.photoFileName = fileName
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finish() {
        button.title = trimmedTitle
        button.showCheckWhenDone = true
        // Photo buttons only record; they never touch the todo list.
        button.linkedCardId = nil
        button.linkedItemId = nil
        button.linkedSeriesId = nil
        button.linkedTodoText = nil
        onDone(button)
    }

    private static func downscaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxDimension else { return image }
        let scale = maxDimension / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// Pan and pinch the photo inside a circle; what is inside the circle is saved.
struct PhotoCircleCropView: View {
    let image: UIImage
    let onConfirm: (CGRect) -> Void
    let onCancel: () -> Void

    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width - 48, 340)
            VStack(spacing: 24) {
                Spacer()
                Text(bilingualString(korean: "끌어서 위치를, 두 손가락으로 크기를 조절하세요",
                                     english: "Drag to move, pinch to zoom"))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.8))
                ZStack {
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: displaySize(side).width, height: displaySize(side).height)
                        .offset(offset)
                    // Dim everything outside the circle.
                    Rectangle()
                        .fill(Color.black.opacity(0.55))
                        .mask {
                            Rectangle().overlay(Circle().blendMode(.destinationOut)).compositingGroup()
                        }
                        .allowsHitTesting(false)
                    Circle().stroke(Color.white, lineWidth: 2).allowsHitTesting(false)
                }
                .frame(width: side, height: side)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    SimultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                offset = clamped(CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                ), side: side)
                            }
                            .onEnded { _ in lastOffset = offset },
                        MagnificationGesture()
                            .onChanged { value in
                                scale = min(max(lastScale * value, 1), 5)
                                offset = clamped(offset, side: side)
                            }
                            .onEnded { _ in
                                lastScale = scale
                                lastOffset = offset
                            }
                    )
                )
                HStack(spacing: 24) {
                    // Small live preview at the Lock Screen size.
                    Image(uiImage: image)
                        .resizable()
                        .frame(width: displaySize(side).width * 58 / side, height: displaySize(side).height * 58 / side)
                        .offset(CGSize(width: offset.width * 58 / side, height: offset.height * 58 / side))
                        .frame(width: 58, height: 58)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.white.opacity(0.5), lineWidth: 1))
                    Text(bilingualString(korean: "잠금화면 크기 미리보기", english: "Lock Screen size"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                Spacer()
                HStack {
                    Button(appString(localized: "common.cancel", defaultValue: "Cancel"), action: onCancel)
                        .foregroundStyle(.white)
                    Spacer()
                    Button(bilingualString(korean: "사용", english: "Use photo")) {
                        onConfirm(cropRect(side: side))
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
            }
            .frame(maxWidth: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
    }

    /// The image scaled to fill the square, times the pinch zoom.
    private func displaySize(_ side: CGFloat) -> CGSize {
        guard image.size.width > 0, image.size.height > 0 else { return CGSize(width: side, height: side) }
        let fill = side / min(image.size.width, image.size.height)
        return CGSize(width: image.size.width * fill * scale, height: image.size.height * fill * scale)
    }

    private func clamped(_ proposed: CGSize, side: CGFloat) -> CGSize {
        let size = displaySize(side)
        let maxX = max(0, (size.width - side) / 2)
        let maxY = max(0, (size.height - side) / 2)
        return CGSize(width: min(max(proposed.width, -maxX), maxX), height: min(max(proposed.height, -maxY), maxY))
    }

    /// Maps the visible square back into image coordinates.
    private func cropRect(side: CGFloat) -> CGRect {
        let size = displaySize(side)
        let pointsPerImageUnit = size.width / max(image.size.width, 1)
        let originX = side / 2 - size.width / 2 + offset.width
        let originY = side / 2 - size.height / 2 + offset.height
        return CGRect(
            x: -originX / pointsPerImageUnit,
            y: -originY / pointsPerImageUnit,
            width: side / pointsPerImageUnit,
            height: side / pointsPerImageUnit
        )
    }
}

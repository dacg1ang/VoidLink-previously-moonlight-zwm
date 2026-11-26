import UIKit

@objc final class RemoteTextPanelViewController: UIViewController, UITextViewDelegate {
    @objc var onClose: (() -> Void)?
    @objc var canUseMicrophone: (() -> Bool)?

    private let editor = UITextView()
    private let card = UIView()
    private let status = UILabel()
    private let speech = RemoteSpeechCapture()
    private var voiceButton: UIButton!
    private var menuButton: UIButton!
    private var pasteButton: UIControl!
    private var sendButton: UIButton!
    private var sendAndEnterButton: UIButton!
    private var top: NSLayoutConstraint!
    private var bottom: NSLayoutConstraint!
    private var keyboardFrame = CGRect.null
    private var speechInsertion: (draft: NSString, selection: NSRange)?
    private var language: RemoteSpeechCapture.Language = .mandarin
    private let closePreference = "remoteTextPanelClosesAfterSending"
    private var closesAfterSending: Bool {
        get { UserDefaults.standard.object(forKey: closePreference) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: closePreference) }
    }
    private var isBusy: Bool { speech.state != .idle }
    private var isClosing = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.18)
        view.accessibilityViewIsModal = true
        view.accessibilityIdentifier = "remoteTextPanel"

        configureEditor()
        configureSpeech()

        let cancel = button("取消", action: #selector(closePanel))
        let title = UILabel()
        title.text = "远程文字"
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.adjustsFontSizeToFitWidth = true
        title.accessibilityTraits.insert(.header)

        voiceButton = button("语音", action: #selector(voiceTapped))
        voiceButton.setImage(UIImage(systemName: "mic"), for: .normal)
        voiceButton.accessibilityIdentifier = "remoteTextVoice"

        menuButton = UIButton(type: .system)
        menuButton.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
        menuButton.accessibilityLabel = "输入选项"
        menuButton.showsMenuAsPrimaryAction = true
        menuButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        rebuildMenu()

        let header = UIStackView(arrangedSubviews: [cancel, title, UIView(), voiceButton, menuButton])
        header.alignment = .center
        header.spacing = 6
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        status.font = .preferredFont(forTextStyle: .footnote)
        status.adjustsFontForContentSizeCategory = true
        status.textColor = .secondaryLabel
        status.numberOfLines = 2
        status.isHidden = true
        status.accessibilityIdentifier = "remoteTextStatus"

        if #available(iOS 16.0, *) {
            var config = UIPasteControl.Configuration()
            config.displayMode = .iconOnly
            let paste = UIPasteControl(configuration: config)
            paste.target = editor
            paste.accessibilityLabel = "粘贴到本地草稿"
            pasteButton = paste
        } else {
            pasteButton = button("粘贴", action: #selector(pasteDraft))
        }
        pasteButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        pasteButton.accessibilityIdentifier = "remoteTextPaste"
        sendButton = button("发送", action: #selector(sendDraft))
        sendButton.accessibilityIdentifier = "remoteTextSend"
        sendAndEnterButton = button("发送并回车", action: #selector(sendDraftAndEnter))
        sendAndEnterButton.accessibilityIdentifier = "remoteTextSendAndEnter"
        sendAndEnterButton.backgroundColor = .systemBlue
        sendAndEnterButton.setTitleColor(.white, for: .normal)
        sendAndEnterButton.setTitleColor(UIColor.white.withAlphaComponent(0.6), for: .disabled)
        sendAndEnterButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        sendAndEnterButton.layer.cornerRadius = 10
        let footer = UIStackView(arrangedSubviews: [pasteButton, UIView(), sendButton, sendAndEnterButton])
        footer.alignment = .center
        footer.spacing = 10

        let stack = UIStackView(arrangedSubviews: [header, editor, status, footer])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = .systemBackground
        card.layer.cornerRadius = 18
        card.layer.shadowColor = UIColor.black.cgColor
        card.layer.shadowOpacity = 0.22
        card.layer.shadowRadius = 18
        card.layer.shadowOffset = CGSize(width: 0, height: 4)
        view.addSubview(card)
        card.addSubview(stack)

        let safe = view.safeAreaLayoutGuide
        top = card.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 6)
        bottom = card.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -6)
        let fullWidth = card.widthAnchor.constraint(equalTo: safe.widthAnchor, constant: -16)
        fullWidth.priority = .defaultHigh
        let preferredHeight = card.heightAnchor.constraint(equalToConstant: 216)
        preferredHeight.priority = .defaultHigh
        let editorHeight = editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 30)
        editorHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            top, bottom, fullWidth, preferredHeight, editorHeight,
            card.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
            card.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -16),
            card.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -4),
            pasteButton.heightAnchor.constraint(equalToConstant: 44)
        ])

        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardChanged(_:)),
                                               name: UIResponder.keyboardWillHideNotification, object: nil)
        refreshActions()
        setStatus("系统键盘听写可能需要联网。")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc func beginEditing() {
        editor.becomeFirstResponder()
    }

    @objc func closePanel() {
        guard !isClosing else { return }
        isClosing = true
        speech.cancel()
        speechInsertion = nil
        editor.resignFirstResponder()
        editor.text = ""
        editor.undoManager?.removeAllActions()
        onClose?()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        positionCard()
    }

    func textViewDidChange(_ textView: UITextView) {
        if !isBusy { setStatus(nil) }
        refreshActions()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        refreshActions()
    }

    private func configureEditor() {
        editor.accessibilityLabel = "本地文字草稿"
        editor.accessibilityIdentifier = "remoteTextDraft"
        editor.delegate = self
        editor.keyboardType = .default
        editor.returnKeyType = .default
        editor.autocorrectionType = .no
        editor.spellCheckingType = .no
        editor.smartQuotesType = .no
        editor.smartDashesType = .no
        editor.smartInsertDeleteType = .no
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.textColor = .label
        editor.backgroundColor = .secondarySystemBackground
        editor.textContainerInset = UIEdgeInsets(top: 7, left: 7, bottom: 7, right: 7)
        editor.layer.cornerRadius = 10
    }

    private func configureSpeech() {
        speech.onState = { [weak self] state in
            guard let self = self, !self.isClosing else { return }
            self.editor.isEditable = state == .idle
            switch state {
            case .idle:
                self.speechInsertion = nil
                self.voiceButton.setTitle("语音", for: .normal)
                self.setStatus(nil)
            case .requestingPermission:
                self.voiceButton.setTitle("取消语音", for: .normal)
                self.setStatus("正在检查语音与麦克风权限…")
            case .recording:
                self.voiceButton.setTitle("停止", for: .normal)
                self.setStatus("正在设备上识别\(self.language.title)…")
            case .finishing:
                self.voiceButton.setTitle("停止中", for: .normal)
                self.setStatus("正在完成识别…")
            }
            self.refreshActions()
        }
        speech.onTranscript = { [weak self] transcript in
            guard let self = self, let insertion = self.speechInsertion else { return }
            self.editor.text = insertion.draft.replacingCharacters(in: insertion.selection, with: transcript)
            let cursor = NSRange(location: insertion.selection.location + transcript.utf16.count, length: 0)
            self.editor.selectedRange = cursor
            self.editor.scrollRangeToVisible(cursor)
        }
        speech.onMessage = { [weak self] in self?.setStatus($0) }
    }

    private func button(_ title: String, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.titleLabel?.adjustsFontSizeToFitWidth = true
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func rebuildMenu() {
        let voices = RemoteSpeechCapture.Language.allCases.map { language in
            UIAction(title: language.title, state: language == self.language ? .on : .off) { [weak self] _ in
                guard let self = self, !self.isBusy else { return }
                self.language = language
                self.rebuildMenu()
            }
        }
        let shortcuts: [(String, UInt16, Bool)] = [
            ("Esc", 0x1B, false), ("Tab", 0x09, false), ("Ctrl+C", 0x43, true),
            ("Ctrl+V", 0x56, true), ("Enter", 0x0D, false)
        ]
        let remoteKeys = shortcuts.map { title, code, control in
            UIAction(title: title) { [weak self] _ in
                guard let self = self, self.canActOnDraft() else { return }
                self.setStatus(self.sendKey(code, control: control) ? nil : "快捷键发送失败，请检查串流。")
            }
        }
        menuButton.menu = UIMenu(children: [
            UIMenu(title: "识别语言", children: voices),
            UIMenu(title: "远程快捷键", children: remoteKeys),
            UIAction(title: "发送后关闭", state: closesAfterSending ? .on : .off) { [weak self] _ in
                guard let self = self else { return }
                self.closesAfterSending.toggle()
                self.rebuildMenu()
            },
            UIAction(title: "收起键盘") { [weak self] _ in
                if self?.canActOnDraft() == true { self?.editor.resignFirstResponder() }
            },
            UIAction(title: "语音隐私") { [weak self] _ in self?.showPrivacy() },
            UIAction(title: "清空草稿", attributes: .destructive) { [weak self] _ in
                guard let self = self, self.canActOnDraft() else { return }
                self.editor.text = ""
                self.editor.undoManager?.removeAllActions()
                self.setStatus(nil)
                self.refreshActions()
            }
        ])
    }

    private func showPrivacy() {
        let alert = UIAlertController(
            title: "语音与草稿",
            message: "面板的语音按钮仅在设备上识别。VoidLink 不保存草稿或录音，只有点发送才会把文字送给串流主机。\n\n系统键盘听写由 Apple 管理，部分设备或语言可能需要联网并将语音交给 Apple 处理。如需离线，请使用面板的语音按钮。",
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: "好", style: .default))
        present(alert, animated: true)
    }

    @objc private func voiceTapped() {
        switch speech.state {
        case .requestingPermission:
            speech.cancel()
        case .recording:
            speech.finish()
        case .finishing:
            break
        case .idle:
            guard canActOnDraft() else { return }
            let draft = (editor.text ?? "") as NSString
            let selection = editor.selectedRange
            guard selection.location <= draft.length, selection.length <= draft.length - selection.location else { return }
            speechInsertion = (draft, selection)
            editor.resignFirstResponder()
            speech.start(language: language, canUseMicrophone: { [weak self] in
                self?.canUseMicrophone?() ?? false
            })
            if !isBusy { speechInsertion = nil }
        }
    }

    @objc private func pasteDraft() {
        if canActOnDraft() { editor.paste(nil) }
    }

    @objc private func sendDraft() {
        send(thenEnter: false)
    }

    @objc private func sendDraftAndEnter() {
        send(thenEnter: true)
    }

    private func send(thenEnter: Bool) {
        guard canActOnDraft() else { return }
        do {
            guard let bytes = try RemoteTextPayload.encode(editor.text ?? "", hasMarkedText: editor.markedTextRange != nil) else { return }
            let result = bytes.withUnsafeBytes { buffer in
                guard let text = buffer.bindMemory(to: CChar.self).baseAddress else { return Int32(-1) }
                return LiSendUtf8TextEvent(text, UInt32(buffer.count))
            }
            guard result == 0 else {
                setStatus("发送队列不可用。草稿已保留，请检查串流后重试。")
                return
            }
            editor.text = ""
            editor.undoManager?.removeAllActions()
            refreshActions()
            if thenEnter && !sendKey(0x0D) {
                setStatus("文字已加入发送队列，回车未能完整提交。请检查主机后再按 Enter。")
            } else if closesAfterSending {
                closePanel()
            } else {
                setStatus("已加入发送队列。")
            }
        } catch RemoteTextPayload.ValidationError.tooLong {
            setStatus("一次最多可发送 4096 个 UTF‑8 字节。请缩短草稿。")
        } catch RemoteTextPayload.ValidationError.containsNull {
            setStatus("草稿包含空字符，请移除后重试。")
        } catch {
            setStatus("请输入要发送的文字。")
        }
    }

    private func sendKey(_ key: UInt16, control: Bool = false) -> Bool {
        let down = CChar(KEY_ACTION_DOWN)
        let up = CChar(KEY_ACTION_UP)
        let ctrl = Int16(bitPattern: 0x80A2)
        let modifiers = control ? CChar(MODIFIER_CTRL) : 0
        let code = Int16(bitPattern: 0x8000 | key)
        if control && LiSendKeyboardEvent(ctrl, down, modifiers) != 0 { return false }
        let pressed = LiSendKeyboardEvent(code, down, modifiers) == 0
        let released = !pressed || LiSendKeyboardEvent(code, up, modifiers) == 0
        let ctrlReleased = !control || LiSendKeyboardEvent(ctrl, up, 0) == 0
        return pressed && released && ctrlReleased
    }

    private func canActOnDraft() -> Bool {
        guard !isBusy, !isClosing else { return false }
        guard editor.markedTextRange == nil else {
            setStatus("请先确认输入法候选词。")
            return false
        }
        return true
    }

    private func refreshActions() {
        guard sendButton != nil else { return }
        let composing = editor.markedTextRange != nil
        let hasText = !(editor.text ?? "").isEmpty
        sendButton.isEnabled = !isBusy && hasText
        sendAndEnterButton.isEnabled = sendButton.isEnabled
        pasteButton.isUserInteractionEnabled = !isBusy && !composing
        menuButton.isEnabled = !isBusy
        voiceButton.isEnabled = speech.state != .finishing
    }

    private func setStatus(_ message: String?) {
        status.text = message
        status.isHidden = message == nil
        if let message = message { UIAccessibility.post(notification: .announcement, argument: message) }
    }

    @objc private func keyboardChanged(_ note: Notification) {
        let info = note.userInfo
        keyboardFrame = note.name == UIResponder.keyboardWillHideNotification
            ? .null : (info?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect ?? .null)
        positionCard()
        let duration = info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double ?? 0.25
        let curve = info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt ?? 0
        UIView.animate(withDuration: duration, delay: 0,
                       options: [UIView.AnimationOptions(rawValue: curve << 16), .beginFromCurrentState]) {
            self.view.layoutIfNeeded()
        }
    }

    private func positionCard() {
        guard let window = view.window else { return }
        let safe = view.bounds.inset(by: view.safeAreaInsets)
        var topInset: CGFloat = 6
        var bottomInset: CGFloat = 6
        if !keyboardFrame.isNull {
            let keyboard = view.convert(keyboardFrame, from: window.screen.coordinateSpace).intersection(safe)
            let width = min(540, safe.width - 16)
            let panelRange = CGRect(x: safe.midX - width / 2, y: safe.minY, width: width, height: safe.height)
            if !keyboard.isEmpty && keyboard.intersects(panelRange) {
                let above = keyboard.minY - safe.minY
                let below = safe.maxY - keyboard.maxY
                if below >= 136 && below > above {
                    topInset += keyboard.maxY - safe.minY
                } else {
                    // Leave room for the two control rows even on a compact iPhone.
                    bottomInset += min(safe.maxY - keyboard.minY, max(0, safe.height - 136))
                }
            }
        }
        if top.constant != topInset { top.constant = topInset }
        if bottom.constant != -bottomInset { bottom.constant = -bottomInset }
    }
}

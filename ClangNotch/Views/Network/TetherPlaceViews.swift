import SwiftUI

private let tetherAccent = Color(red: 1.0, green: 0.62, blue: 0.2)

/// Wings of the dropdown: what is happening on the left, where on the right.
struct TetherPeekHeader: View {
    let placeName: String

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "personalhotspot")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tetherAccent)
                Text(L("테더링", "Tethering", "网络共享"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.8))
                Spacer(minLength: 0)
            }
            // 4, not 12: in English "Tethering" (52 pt after a 16 pt icon) ended
            // 2.5 pt inside the physical notch and read as cut off (user, 2026-11-16). The row is
            // 420 wide with 35 pt insets, so the word now ends 5.5 pt short of a 185 pt notch.
            .padding(.leading, 4)

            Spacer()

            Text(placeName)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 90, alignment: .trailing)
                .padding(.trailing, 14)
        }
    }
}

struct TetherPeekContent: View {
    let placeName: String

    var body: some View {
        VStack(spacing: 2) {
            Text(L("\(placeName)에서 아이폰 테더링 사용 중", "Tethering to iPhone at \(placeName)", "正在 \(placeName) 用 iPhone 网络共享"))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(NotchPalette.ink)
            Text(L("Wi-Fi로 바꾸면 데이터를 아낄 수 있어요", "Switch to Wi-Fi to save data", "换成 Wi-Fi 更省流量"))
                .font(.system(size: 11))
                .foregroundColor(NotchPalette.ink.opacity(0.55))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }
}

struct TetherPlacesSettingsView: View {
    @ObservedObject private var monitor = TetherPlaceMonitor.shared
    @ObservedObject private var network = NetworkInfoManager.shared
    @State private var newName = ""
    @State private var removalID: TetherPlace.ID?

    private let radiusOptions: [Double] = [100, 200, 500, 1000]

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Section {
            ForEach(monitor.places) { place in
                HStack {
                    TextField(L("장소 이름", "Place name", "地点名称"), text: Binding(
                        get: { place.name },
                        set: { monitor.rename($0, for: place.id) }
                    ))
                    Button {
                        openInMaps(place)
                    } label: {
                        Image(systemName: "map")
                    }
                    .buttonStyle(.borderless)
                    .help(L("지도에서 보기", "Show in Maps", "在地图中显示"))
                    Picker(L("반경", "Radius", "半径"), selection: Binding(
                        get: { place.radius },
                        set: { monitor.setRadius($0, for: place.id) }
                    )) {
                        ForEach(radiusOptions, id: \.self) { Text("\(Int($0))m").tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    Button {
                        removalID = place.id
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .help(L("장소 삭제", "Delete place", "删除地点"))
                }
                // Re-adding a place means standing there again, so deleting asks first.
                .confirmationDialog(
                    L("'\(place.name)' 장소를 삭제할까요?", "Delete \u{201C}\(place.name)\u{201D}?", "删除“\(place.name)”？"),
                    isPresented: Binding(
                        get: { removalID == place.id },
                        set: { if !$0 { removalID = nil } }
                    )
                ) {
                    Button(L("삭제", "Delete", "删除"), role: .destructive) { monitor.remove(place.id) }
                    Button(L("취소", "Cancel", "取消"), role: .cancel) {}
                } message: {
                    Text(L("다시 추가하려면 그 장소에서 '현재 위치 추가' 클릭",
                           "To add it back, click Add current location while there", "要加回来，在那里点「添加当前位置」即可"))
                }
            }
            HStack {
                TextField(L("장소 이름 (집, 회사…)", "Place name (home, office…)", "地点名称（家、公司…）"), text: $newName)
                if network.hasLocationAccess {
                    Button(monitor.isLocating ? L("위치 확인 중…", "Locating…", "正在定位…") : L("현재 위치 추가", "Add current location", "添加当前位置")) {
                        guard !NSApp.isComposing else { return }
                        monitor.addCurrentLocation(named: trimmedName.isEmpty ? L("장소 \(monitor.places.count + 1)", "Place \(monitor.places.count + 1)", "地点 \(monitor.places.count + 1)") : trimmedName)
                        newName = ""
                    }
                    .disabled(monitor.isLocating)
                } else {
                    Button(L("위치 권한 허용…", "Allow location access…", "允许定位权限…")) { network.requestAccess() }
                }
            }
            Text(L("저장한 장소(집, 회사…)에서 맥이 위의 아이폰 핫스팟으로 테더링하면 노치가 알려 줌. Wi-Fi로 바꾸면 데이터를 아낄 수 있음. SKT가 아니어도 됨",
                   "When the Mac tethers to the iPhone hotspot above at a saved place (home, office…), the notch says so. Switching to Wi-Fi saves data. Works with any carrier", "Mac 在保存的地点（家、公司…）连上面的 iPhone 热点时，刘海会提醒你。换成 Wi-Fi 更省流量。任何运营商都适用"))
                .font(.caption).foregroundColor(.secondary)
            if let error = monitor.lastError {
                Text(error).font(.caption).foregroundColor(.secondary)
            }
        } header: {
            Text(L("테더링 장소 알림", "Tethering place alerts", "网络共享地点提醒"))
        }
    }

    private func openInMaps(_ place: TetherPlace) {
        var components = URLComponents()
        components.scheme = "maps"
        components.queryItems = [
            URLQueryItem(name: "ll", value: "\(place.latitude),\(place.longitude)"),
            URLQueryItem(name: "q", value: place.name)
        ]
        if let url = components.url { NSWorkspace.shared.open(url) }
    }
}

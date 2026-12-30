import MapKit
import SwiftUI

struct PhotoMiniMapCard: View {
    @EnvironmentObject var state: AppState
    let photo: PhotoItem
    @State private var cameraPosition: MapCameraPosition

    init(photo: PhotoItem) {
        self.photo = photo
        _cameraPosition = State(initialValue: Self.regionPosition(for: photo))
    }

    private static func regionPosition(for photo: PhotoItem) -> MapCameraPosition {
        let coord = CLLocationCoordinate2D(latitude: photo.gpsLat, longitude: photo.gpsLon)
        return .region(MKCoordinateRegion(
            center: coord,
            span: MKCoordinateSpan(latitudeDelta: 0.45, longitudeDelta: 0.45)
        ))
    }

    private var coordKey: String {
        "\(Int((photo.gpsLat * 10000).rounded()))_\(Int((photo.gpsLon * 10000).rounded()))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("LOCATION")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)
                Spacer()
                if photo.hasGPS {
                    Text(photo.geoSourceBadge)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(
                            photo.geoSource == 1 ? PCTheme.pickGreen :
                            (photo.geoSource == 3 ? PCTheme.accentBlue : PCTheme.accentWarm)
                        )
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            (photo.geoSource == 1 ? PCTheme.pickGreen :
                             (photo.geoSource == 3 ? PCTheme.accentBlue : PCTheme.accentWarm)).opacity(0.16)
                        )
                        .clipShape(Capsule())
                }
            }

            if photo.hasGPS {
                let coord = CLLocationCoordinate2D(latitude: photo.gpsLat, longitude: photo.gpsLon)

                Map(position: $cameraPosition, interactionModes: []) {
                    Annotation(photo.locationLabel.isEmpty ? "Photo" : photo.locationLabel, coordinate: coord) {
                        ZStack {
                            Circle()
                                .fill(PCTheme.accentWarm.opacity(0.28))
                                .frame(width: 24, height: 24)
                            Circle()
                                .fill(PCTheme.accentWarm)
                                .frame(width: 11, height: 11)
                                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        }
                    }
                }
                .mapStyle(.standard(elevation: .flat))
                .frame(height: 126)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.borderSubtle, lineWidth: 1))
                .onTapGesture { state.showMapSheet = true }
                .pointingHand()
                .onChange(of: coordKey) { _, _ in
                    cameraPosition = Self.regionPosition(for: photo)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(photo.locationLabel.isEmpty ? "Coordinates Only" : photo.locationLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                        .lineLimit(1)
                    Text(String(format: "%.4f°, %.4f°", photo.gpsLat, photo.gpsLon))
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(PCTheme.textMuted)
                }

                HStack(spacing: 5) {
                    Button {
                        state.openGeoCorrection(for: photo)
                    } label: {
                        Label("Fix Place", systemImage: "pencil.and.outline")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(PCTheme.accentForeground)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4.5)
                            .background(PCTheme.accentWarm)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help("Fix place & teach AI for similar shots")

                    Button {
                        state.showMapSheet = true
                    } label: {
                        Image(systemName: "map")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(width: 26, height: 23)
                            .background(PCTheme.elevatedBg)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help("Open Map")

                    Button {
                        state.detectLocationForActivePhoto()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10.5, weight: .medium))
                            .frame(width: 26, height: 23)
                            .background(PCTheme.elevatedBg)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help("Re-detect Location")

                    Button {
                        state.clearLocation(for: [photo.id])
                    } label: {
                        Image(systemName: "location.slash")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(PCTheme.rejectRed)
                            .frame(width: 26, height: 23)
                            .background(PCTheme.elevatedBg)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .pointingHand()
                    .help("Clear Location")
                }
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "location.slash")
                        .font(.system(size: 18))
                        .foregroundColor(PCTheme.textMuted)
                    Text("No GPS tag in EXIF.")
                        .font(.system(size: 11))
                        .foregroundColor(PCTheme.textMuted)
                    HStack(spacing: 5) {
                        Button {
                            state.detectLocationForActivePhoto()
                        } label: {
                            Label("Detect", systemImage: "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(PCTheme.accentForeground)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(state.hasGeoCLIP ? PCTheme.accentWarm : PCTheme.elevatedBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .pointingHand(state.hasGeoCLIP)
                        .disabled(!state.hasGeoCLIP)

                        Button {
                            state.openGeoCorrection(for: photo)
                        } label: {
                            Text("Set")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(PCTheme.textPrimary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(PCTheme.elevatedBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .help("Search & teach exact place")

                        Button {
                            state.organizePhotosByLocation()
                        } label: {
                            Text("All")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(PCTheme.textPrimary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(PCTheme.elevatedBg)
                                .clipShape(RoundedRectangle(cornerRadius: 5))
                        }
                        .buttonStyle(.plain)
                        .pointingHand()
                        .help("Organize entire catalog by EXIF GPS + GeoCLIP AI")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
        }
        .padding(11)
        .background(PCTheme.cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct GeoCorrectionSheetView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss
    let context: GeoCorrectionContext

    @State private var query = ""
    @State private var results: [ResolvedGeoPlace] = []
    @State private var selectedPlace: ResolvedGeoPlace? = nil
    @State private var isSearching = false
    @State private var searchError: String? = nil
    @State private var scope: GeoCorrectionScope
    @State private var teachAI = true

    init(context: GeoCorrectionContext) {
        self.context = context
        if !context.currentLocationLabel.isEmpty {
            _scope = State(initialValue: .sameLocation)
        } else if context.folderPath != nil {
            _scope = State(initialValue: .sameFolder)
        } else if context.selectedIDs.count > 1 {
            _scope = State(initialValue: .selected)
        } else {
            _scope = State(initialValue: .singlePhoto)
        }
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        searchError = nil

        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = trimmed
        let search = MKLocalSearch(request: req)
        search.start { response, error in
            DispatchQueue.main.async {
                self.isSearching = false
                if let error {
                    self.searchError = error.localizedDescription
                    return
                }
                let items = response?.mapItems ?? []
                let mapped: [ResolvedGeoPlace] = items.prefix(8).compactMap { item in
                    let coord = item.placemark.coordinate
                    guard CLLocationCoordinate2DIsValid(coord) else { return nil }
                    let country = item.placemark.country ?? ""
                    let city = item.placemark.locality
                        ?? item.placemark.administrativeArea
                        ?? item.placemark.subAdministrativeArea
                        ?? item.name
                        ?? trimmed
                    let namePart = item.name ?? city
                    let regionPart = item.placemark.administrativeArea ?? country
                    let label: String
                    if !regionPart.isEmpty && !namePart.localizedCaseInsensitiveContains(regionPart) {
                        label = "\(namePart), \(regionPart)"
                    } else if !country.isEmpty && !namePart.localizedCaseInsensitiveContains(country) {
                        label = "\(namePart), \(country)"
                    } else {
                        label = namePart
                    }
                    return ResolvedGeoPlace(
                        lat: coord.latitude,
                        lon: coord.longitude,
                        country: country,
                        city: city,
                        label: label
                    )
                }
                self.results = mapped
                if self.selectedPlace == nil {
                    self.selectedPlace = mapped.first
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(PCTheme.accentWarmSoft)
                        .frame(width: 34, height: 34)
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(PCTheme.accentWarm)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fix & Teach Location")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(PCTheme.textPrimary)
                    Text(context.currentLocationLabel.isEmpty ? "Search real place and optionally teach AI" : "Current: \(context.currentLocationLabel)")
                        .font(.system(size: 11))
                        .foregroundColor(PCTheme.textMuted)
                        .lineLimit(1)
                }
                Spacer()
                if state.geoPrototypeCount > 0 {
                    Button("Reset Learned (\(state.geoPrototypeCount))") {
                        state.clearLearnedGeoPrototypes()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(PCTheme.rejectRed)
                    .buttonStyle(.plain)
                    .pointingHand()
                }
            }

            PCHairline()

            // Live MKLocalSearch input
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(PCTheme.textMuted)
                    .font(.system(size: 12))
                TextField("e.g. Mount Shasta, Шаста, Lake Tahoe...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit { runSearch() }
                Button {
                    runSearch()
                } label: {
                    if isSearching {
                        ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                    } else {
                        Text("Search")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(PCTheme.accentForeground)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(PCTheme.accentWarm)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .buttonStyle(.plain)
                .pointingHand(!isSearching)
                .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(PCTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(PCTheme.borderSubtle, lineWidth: 1))

            if let err = searchError {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundColor(PCTheme.rejectRed)
            }

            // Search results
            if !results.isEmpty {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(results) { item in
                            let isSel = selectedPlace?.id == item.id
                            Button {
                                selectedPlace = item
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: isSel ? "checkmark.circle.fill" : "mappin.circle")
                                        .foregroundColor(isSel ? PCTheme.accentWarm : PCTheme.textMuted)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.label)
                                            .font(.system(size: 12, weight: isSel ? .semibold : .medium))
                                            .foregroundColor(PCTheme.textPrimary)
                                            .lineLimit(1)
                                        Text(String(format: "%.4f°, %.4f°", item.lat, item.lon))
                                            .font(.system(size: 9.5, design: .monospaced))
                                            .foregroundColor(PCTheme.textMuted)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(isSel ? PCTheme.accentWarmSoft : PCTheme.cardBg)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(isSel ? PCTheme.accentWarm.opacity(0.55) : PCTheme.borderSubtle, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                    }
                }
                .frame(maxHeight: 165)
            }

            // Scope
            VStack(alignment: .leading, spacing: 6) {
                Text("APPLY TO")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundColor(PCTheme.textMuted)
                Picker("", selection: $scope) {
                    if !context.currentLocationLabel.isEmpty {
                        Text("All in \"\(context.currentLocationLabel)\"").tag(GeoCorrectionScope.sameLocation)
                    }
                    if context.folderPath != nil {
                        Text("Same Folder").tag(GeoCorrectionScope.sameFolder)
                    }
                    if context.selectedIDs.count > 1 {
                        Text("Selected (\(context.selectedIDs.count))").tag(GeoCorrectionScope.selected)
                    }
                    Text("This Photo").tag(GeoCorrectionScope.singlePhoto)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Toggle(isOn: $teachAI) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Teach AI this place (few-shot CLIP memory)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                    Text("Saves visual embeddings locally so future similar shots resolve here automatically")
                        .font(.system(size: 9.5))
                        .foregroundColor(PCTheme.textMuted)
                }
            }
            .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .pointingHand()
                Button {
                    if let place = selectedPlace {
                        state.applyGeoCorrection(place: place, scope: scope, teachAI: teachAI, context: context)
                        dismiss()
                    }
                } label: {
                    Label("Apply Location", systemImage: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(PCTheme.accentForeground)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(selectedPlace != nil ? PCTheme.accentWarm : PCTheme.textMuted.opacity(0.4))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .pointingHand(selectedPlace != nil)
                .disabled(selectedPlace == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 460)
        .background(PCTheme.panelBg)
    }
}

struct CatalogMapSheet: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "map.fill")
                    .foregroundColor(PCTheme.accentWarm)
                Text("Locations Map")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(PCTheme.textPrimary)
                Text("\(state.locations.count) place(s)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(PCTheme.textMuted)
                Spacer()
                if state.geoPrototypeCount > 0 {
                    Button("Reset Learned (\(state.geoPrototypeCount))") {
                        state.clearLearnedGeoPrototypes()
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(PCTheme.rejectRed)
                    .buttonStyle(.plain)
                    .pointingHand()
                }
                Button {
                    dismiss()
                    state.openGeoCorrection(for: state.activePhoto)
                } label: {
                    Label("Fix Place", systemImage: "pencil.and.outline")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(PCTheme.textPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(PCTheme.elevatedBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .pointingHand()
                Button {
                    state.organizePhotosByLocation()
                } label: {
                    Label(state.isOrganizingGeo ? "Organizing..." : "Organize by Location", systemImage: "location.magnifyingglass")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(PCTheme.accentForeground)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(PCTheme.accentWarm)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .pointingHand(!state.isOrganizingGeo)
                .disabled(state.isOrganizingGeo)

                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .pointingHand()
            }
            .padding(14)
            .background(PCTheme.panelBg)

            PCHairline()

            if state.locations.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "globe.europe.africa")
                        .font(.system(size: 40, weight: .light))
                        .foregroundColor(PCTheme.textMuted)
                    Text("No locations")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(PCTheme.textPrimary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PCTheme.canvasBg)
            } else {
                Map {
                    ForEach(state.locations) { loc in
                        let coord = CLLocationCoordinate2D(latitude: loc.lat, longitude: loc.lon)
                        Annotation(loc.label, coordinate: coord) {
                            Button {
                                state.selectView(.location(loc.label))
                                state.mode = .catalog
                                dismiss()
                            } label: {
                                HStack(spacing: 4) {
                                    Circle()
                                        .fill(loc.aiCount > 0 ? PCTheme.accentWarm : PCTheme.pickGreen)
                                        .frame(width: 7, height: 7)
                                    Text(loc.city.isEmpty ? loc.label : loc.city)
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundColor(.white)
                                    Text("\(loc.count)")
                                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                        .foregroundColor(PCTheme.accentForeground)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(PCTheme.accentWarm)
                                        .clipShape(Capsule())
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(PCTheme.panelBg.opacity(0.94))
                                .clipShape(Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.25), lineWidth: 1))
                                .shadow(color: .black.opacity(0.5), radius: 6, y: 2)
                            }
                            .buttonStyle(.plain)
                            .pointingHand()
                        }
                    }
                }
                .mapStyle(.standard(elevation: .realistic))
            }
        }
        .frame(width: 820, height: 560)
        .background(PCTheme.panelBg)
    }
}

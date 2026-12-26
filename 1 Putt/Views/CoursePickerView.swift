import MapKit
import SwiftUI

struct CoursePickerView: View {
    private enum Tab: String, CaseIterable, Identifiable {
        case tour = "PGA Tour"
        case nearby = "Nearby"

        var id: String { rawValue }
    }

    @State private var tab = Tab.tour
    @StateObject private var location = CourseLocationProvider()
    @State private var searchText = ""
    @State private var courses: [CourseSummary] = []
    @State private var isLoading = false
    @State private var isImporting = false
    @State private var errorMessage: String?
    /// The error came from opening a course, so it is shown on either tab.
    @State private var importFailed = false
    @State private var showUnavailableAlert = false
    @State private var selectedCourse: Course?
    @State private var camera: MapCameraPosition = .automatic
    @State private var lastSearchWasNamed = false

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var tourCourses: [TourCourse] {
        query.isEmpty ? TourCourses.all : TourCourses.all.filter { $0.matches(query) }
    }

    private var mapCourses: [CourseSummary] {
        tab == .tour ? tourCourses.compactMap(\.summary) : visibleCourses
    }

    private var visibleCourses: [CourseSummary] {
        guard !query.isEmpty else { return courses }
        return courses.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Courses", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            searchBar
            if tab == .nearby, let status = location.statusMessage {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }
            map
            if tab == .tour {
                tourList
            } else {
                courseList
            }
            Text("© OpenStreetMap contributors")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        .background(AppTheme.pageBackground)
        .navigationTitle("Courses")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selectedCourse) { course in
            CourseRoundView(course: course)
        }
        .overlay {
            if isImporting || (isLoading && tab == .nearby) {
                ProgressView(isImporting ? "Opening course…" : "Finding courses…")
                    .padding(16)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .alert("Courses", isPresented: Binding(
            get: { errorMessage != nil && (tab == .nearby || importFailed) },
            set: { if !$0 { errorMessage = nil; importFailed = false } }
        )) {
            Button("Retry") {
                errorMessage = nil
                Task {
                    if lastSearchWasNamed {
                        await searchCourses()
                    } else {
                        await loadNearbyCourses()
                    }
                }
            }
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("Course Unavailiable", isPresented: $showUnavailableAlert) {
            Button("OK", role: .cancel) {
                showUnavailableAlert = false
            }
        }
        .onAppear {
            location.start()
            if location.latitude != nil {
                Task { await loadNearbyCourses() }
            }
        }
        .onChange(of: location.latitude) { _, _ in
            updateCamera()
            guard query.isEmpty else { return }
            Task { await loadNearbyCourses() }
        }
        .onChange(of: tab) { _, _ in updateCamera() }
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(tab == .tour ? "Search PGA Tour courses" : "Search OpenStreetMap golf courses", text: $searchText)
                .textInputAutocapitalization(.words)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .onSubmit {
                    if tab == .nearby { Task { await searchCourses() } }
                }
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            if tab == .nearby {
                Button("Search") {
                    Task { await searchCourses() }
                }
                .font(.subheadline.weight(.semibold))
            }
        }
        .padding(10)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var map: some View {
        Map(position: $camera) {
            ForEach(mapCourses) { course in
                Annotation(course.name, coordinate: CLLocationCoordinate2D(latitude: course.latitude, longitude: course.longitude)) {
                    Button {
                        Task { await importCourse(course) }
                    } label: {
                        Image(systemName: "flag.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .padding(6)
                            .background(AppTheme.red, in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .mapStyle(.imagery)
        .frame(height: 240)
    }

    /// The courses that ship with the app.
    private var tourList: some View {
        List(tourCourses) { course in
            Button {
                guard let summary = course.summary else { return }
                Task { await importCourse(summary) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(course.name)
                            .foregroundStyle(.primary)
                        Text("\(course.event) · \(course.place)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
        }
        .listStyle(.plain)
        .overlay {
            if tourCourses.isEmpty {
                ContentUnavailableView {
                    Label("No PGA Tour course found", systemImage: "flag")
                } description: {
                    Text("Look for it in all mapped courses instead.")
                } actions: {
                    Button("Search all courses") {
                        tab = .nearby
                        Task { await searchCourses() }
                    }
                }
            }
        }
    }

    private var courseList: some View {
        List(visibleCourses) { course in
            Button {
                Task { await importCourse(course) }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(course.name)
                            .foregroundStyle(.primary)
                        Text(distanceLabel(course))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "square.and.arrow.down")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .overlay {
            if visibleCourses.isEmpty && !isLoading {
                ContentUnavailableView(
                    "No courses",
                    systemImage: "flag",
                    description: Text("Search OpenStreetMap for a golf course to import.")
                )
            }
        }
    }

    private func distanceLabel(_ course: CourseSummary) -> String {
        guard let meters = course.distanceMeters else { return "Distance unknown" }
        let miles = meters / 1609.344
        if miles < 0.1 {
            return String(format: "%.0f yd", meters / 0.9144)
        }
        return String(format: "%.1f mi", miles)
    }

    private func loadNearbyCourses() async {
        guard let latitude = location.latitude, let longitude = location.longitude else { return }
        lastSearchWasNamed = false
        isLoading = true
        defer { isLoading = false }
        do {
            let query = OverpassClient.nearbyCoursesQuery(latitude: latitude, longitude: longitude)
            let response = try await OverpassClient.fetch(query: query)
            courses = CourseImporter.summaries(from: response, userLatitude: latitude, userLongitude: longitude)
            updateCamera()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func searchCourses() async {
        let query = self.query
        guard !query.isEmpty else {
            await loadNearbyCourses()
            return
        }
        lastSearchWasNamed = true
        isLoading = true
        defer { isLoading = false }
        do {
            let overpass = OverpassClient.namedCoursesQuery(
                name: query,
                latitude: location.latitude,
                longitude: location.longitude
            )
            let response = try await OverpassClient.fetch(query: overpass)
            courses = CourseImporter.summaries(
                from: response,
                userLatitude: location.latitude,
                userLongitude: location.longitude
            )
            updateCamera()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func importCourse(_ summary: CourseSummary) async {
        isImporting = true
        defer { isImporting = false }
        do {
            let course = try await CourseImporter.importCourse(summary)
            guard CourseImporter.isMapped(course) else {
                showUnavailableAlert = true
                return
            }
            selectedCourse = course
        } catch is CourseImportError {
            showUnavailableAlert = true
        } catch {
            importFailed = true
            errorMessage = error.localizedDescription
        }
    }

    private func updateCamera() {
        guard tab == .nearby else {
            camera = .automatic
            return
        }
        if let latitude = location.latitude, let longitude = location.longitude, courses.isEmpty {
            camera = .region(
                MKCoordinateRegion(
                    center: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    span: MKCoordinateSpan(latitudeDelta: 0.45, longitudeDelta: 0.45)
                )
            )
            return
        }
        let latitudes = courses.map(\.latitude)
        let longitudes = courses.map(\.longitude)
        guard let minLat = latitudes.min(), let maxLat = latitudes.max(),
              let minLon = longitudes.min(), let maxLon = longitudes.max() else { return }
        camera = .region(
            MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2),
                span: MKCoordinateSpan(
                    latitudeDelta: max(0.12, (maxLat - minLat) * 1.4),
                    longitudeDelta: max(0.12, (maxLon - minLon) * 1.4)
                )
            )
        )
    }
}

struct CourseRoundView: View {
    @State private var course: Course
    @State private var holeIndex = 0
    @State private var round: Round3DStart?
    @State private var isRefreshing = false
    @State private var refreshError: String?

    /// The holes to play in 3D.
    private struct Round3DStart: Identifiable {
        let id = UUID()
        let holes: [Hole]
    }

    init(course: Course) {
        _course = State(initialValue: course)
    }

    var body: some View {
        VStack(spacing: 0) {
            HoleView(hole: course.holes[holeIndex], courseName: course.name, tracksShots: round == nil)
            HStack(spacing: 10) {
                Button("Play 3D (\(course.holes.count) holes)") {
                    round = Round3DStart(holes: course.holes)
                }
                .buttonStyle(.borderedProminent)
                Button("Play this hole in 3D") {
                    round = Round3DStart(holes: [course.holes[holeIndex]])
                }
                .buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.semibold))
            .tint(AppTheme.red)
            .disabled(!CourseImporter.isMapped(course) || isRefreshing)
            .padding(.top, 6)
            HStack {
                Button("Previous") {
                    holeIndex = max(0, holeIndex - 1)
                }
                .disabled(holeIndex == 0)
                Spacer()
                Text("Hole \(course.holes[holeIndex].number) of \(course.holes.count)")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("Next") {
                    holeIndex = min(course.holes.count - 1, holeIndex + 1)
                }
                .disabled(holeIndex >= course.holes.count - 1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .navigationTitle(course.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isRefreshing {
                    ProgressView()
                } else if CourseImporter.canRefresh(course) {
                    Button("Update course", systemImage: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                }
            }
        }
        .alert("Couldn't update the course", isPresented: Binding(
            get: { refreshError != nil },
            set: { if !$0 { refreshError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(refreshError ?? "")
        }
        .fullScreenCover(item: $round) { start in
            XotraxRoundView(course: course, holes: start.holes)
        }
    }

    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let updated = try await CourseImporter.refresh(course)
            holeIndex = min(holeIndex, updated.holes.count - 1)
            course = updated
        } catch {
            refreshError = error.localizedDescription
        }
    }
}

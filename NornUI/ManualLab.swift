#if DEBUG && NORN_MANUAL
  import SwiftUI
  private actor LabVault: NornCredentialVault {
    let token: String
    init(_ token: String) { self.token = token }
    func credential(for identifier: String) throws -> NornCredential? {
      try NornCredential(accessToken: token)
    }
    func store(_ credential: NornCredential, for identifier: String) throws {
      throw CancellationError()
    }
    func removeCredential(for identifier: String) throws { throw CancellationError() }
  }
  @main struct ManualApp: App {
    var body: some Scene {
      Window("NornManual · Local orders", id: "lab") { Lab().frame(minWidth: 510, minHeight: 530) }
        .defaultSize(width: 600, height: 770)
    }
  }
  struct Lab: View {
    @State var choice = "candidate"
    @State var probe: URLRequest?
    @State var client: NornClient?
    @State var review: NornLaunchReview?
    @State var receipt: NornLaunchReviewReceipt?
    @State var message = "Loading review…"
    @State var profileID = UUID()
    var body: some View {
      Form {
        Section("Orders · Disposable local guest") {
          Picker("Release", selection: $choice) {
            Text("Baseline").tag("combined")
            Text("Canary / retry").tag("candidate")
          }.pickerStyle(.segmented)
        }
        if let client, let review, let receipt {
          LocalDeploymentView(
            profileID: profileID, review: review, receipt: receipt, requester: "author",
            canUseLocalExecutor: true, issueMutationContext: { .lab(profileID) },
            onLoad: { r, _, _ in
              do {
                let current = try await client.localDeployment(reviewID: r.id)
                if current.reason == "review_recheck_required", let probe,
                  probe.url?.lastPathComponent == r.id
                {
                  let session = URLSession(configuration: .ephemeral)
                  defer { session.finishTasksAndInvalidate() }
                  let (_, response) = try await session.data(for: probe)
                  if (response as? HTTPURLResponse)?.statusCode == 204 {
                    return .found(try await client.localDeployment(reviewID: r.id))
                  }
                }
                return .found(current)
              } catch {
                print(error.localizedDescription)
                return nil
              }
            },
            onPerform: { r, _, req, key, _ in
              try? await client.performLocalDeployment(
                reviewID: r.id, request: req, idempotencyKey: key)
            }
          ).id(review.id)
        } else {
          Text(message)
        }
      }.formStyle(.grouped).task(id: choice) {
        review = nil
        do {
          guard let file = ProcessInfo.processInfo.environment["LAB_FILE"] else {
            message = "Open with a disposable lab session."
            return
          }
          let data = try Data(contentsOf: URL(fileURLWithPath: file))
          let info = try JSONDecoder().decode([String: String].self, from: data)
          guard let address = info["url"], let url = URL(string: address), url.host == "127.0.0.1",
            url.scheme == "http", url.port != nil, let token = info["token"], let id = info[choice]
          else {
            message = "Invalid local session."
            return
          }
          let p = NornServerProfile(name: "Local guest", baseURL: url)
          let c = try NornClient(
            profile: p, credentialVault: LabVault(token),
            session: URLSession(configuration: .ephemeral))

          let r = try await c.launchReview(id: id)
          let status = try await c.launchReviewStatus(id: id)
          try Task.checkCancellation()
          var request = URLRequest(
            url: url.appendingPathComponent("api/lab/recheck").appendingPathComponent(id))
          request.httpMethod = "POST"
          request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
          probe = request
          guard let saved = status.receipt else {
            message = "Missing approval receipt."
            return
          }
          client = c
          receipt = saved
          review = r
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
      }
    }
  }
#endif

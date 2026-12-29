import Verdi

/// Production executable boundary. Tests link Verdi without launching this entry point.
@main
enum VerdiLauncher {
    static func main() {
        VerdiApp.main()
    }
}

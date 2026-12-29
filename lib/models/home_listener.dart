/// The services that can fill Home's listening shelves.
enum ListeningSource {
  listenBrainz('ListenBrainz'),
  lastfm('Last.fm');

  const ListeningSource(this.label);

  final String label;
}

/// Who Home's listening shelves are for. [access] is what [source] is read
/// with: the address of a ListenBrainz server, or a Last.fm API key.
typedef HomeListener = ({ListeningSource source, String user, String access});

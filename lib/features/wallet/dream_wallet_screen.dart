import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../../core/services/dream_wallet_service.dart';
import '../../core/theme/app_theme.dart';

class DreamWalletChip extends StatefulWidget {
  const DreamWalletChip({super.key});
  @override
  State<DreamWalletChip> createState() => _DreamWalletChipState();
}

class _DreamWalletChipState extends State<DreamWalletChip> {
  final _service = DreamWalletService();
  late final _wallet = _service.watchWallet();

  @override
  void initState() {
    super.initState();
    _service.ensureWallet().catchError((Object _) {});
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
    stream: _wallet,
    builder: (context, snapshot) {
      final available = snapshot.data?.data()?['available'] as int?;
      return TextButton.icon(
        style: TextButton.styleFrom(foregroundColor: DreamColors.pink, padding: const EdgeInsets.symmetric(horizontal: 7)),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DreamWalletScreen())),
        icon: const Icon(Icons.stars_rounded, size: 19),
        label: Text(available == null ? 'Wallet' : '$available', maxLines: 1),
      );
    },
  );
}

class DreamWalletScreen extends StatefulWidget {
  const DreamWalletScreen({super.key});
  @override
  State<DreamWalletScreen> createState() => _DreamWalletScreenState();
}

class _DreamWalletScreenState extends State<DreamWalletScreen> {
  final _service = DreamWalletService();
  late Future<void> _ready = _service.ensureWallet();
  late final _wallet = _service.watchWallet();
  late final _history = _service.watchTransactions();

  Widget _balance(Map<String, dynamic> data) => Container(
    padding: const EdgeInsets.all(22),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(24),
      gradient: LinearGradient(colors: [DreamColors.violet.withValues(alpha: .42), DreamColors.surface2]),
      border: Border.all(color: DreamColors.violet.withValues(alpha: .5)),
    ),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: const [Icon(Icons.stars_rounded, color: DreamColors.pink), SizedBox(width: 8), Text('Available Dream Tokens')]),
      const SizedBox(height: 10),
      Text('${data['available'] ?? 0}', style: const TextStyle(fontSize: 44, fontWeight: FontWeight.bold, color: DreamColors.text)),
      const SizedBox(height: 6),
      Text('${data['reserved'] ?? 0} tokens reserved for generation', style: const TextStyle(color: DreamColors.muted)),
      const SizedBox(height: 14),
      const Text('Tokens reserved for a dream are spent only when the result is saved. Failed dreams return the reserved tokens.',
        style: TextStyle(fontSize: 13, color: DreamColors.muted)),
    ]),
  );

  Widget _price(IconData icon, String label, int price) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: Icon(icon, color: DreamColors.violet),
    title: Text(label),
    trailing: Text('$price tokens', style: const TextStyle(fontWeight: FontWeight.bold)),
  );

  Widget _entry(Map<String, dynamic> data) {
    final event = data['event'];
    final amount = data['amount'] as int? ?? 0;
    final type = data['type'] == 'movie' ? 'movie' : 'image';
    final label = switch (event) {
      'welcome' => 'Welcome tokens',
      'test_grant' => 'Beta token grant',
      'hold' => 'Reserved for dream $type',
      'capture' => 'Dream $type completed',
      'refund' => 'Returned — dream $type',
      _ => 'Token activity',
    };
    final timestamp = data['createdAt'] as Timestamp?;
    final when = timestamp?.toDate().toLocal();
    final date = when == null ? '' : '${when.year}-${when.month.toString().padLeft(2, '0')}-${when.day.toString().padLeft(2, '0')}';
    final credit = event == 'welcome' || event == 'test_grant' || event == 'refund';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        backgroundColor: DreamColors.surface2,
        child: Icon(credit ? Icons.add : event == 'capture' ? Icons.check : Icons.hourglass_top,
          color: credit ? Colors.greenAccent : DreamColors.violet, size: 19)),
      title: Text(label),
      subtitle: Text('$date  ·  Balance ${data['availableAfter'] ?? 0}'),
      trailing: Text(event == 'capture' ? '$amount spent' : credit ? '+$amount' : '-$amount',
        style: TextStyle(fontWeight: FontWeight.w600, color: credit ? Colors.greenAccent : DreamColors.text)),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Dream Token Wallet')),
    body: FutureBuilder<void>(future: _ready, builder: (context, ready) {
      if (ready.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
      if (ready.hasError) return Center(child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Icon(Icons.account_balance_wallet_outlined, size: 42, color: DreamColors.muted),
          const SizedBox(height: 12),
          const Text('Could not connect to your wallet.', textAlign: TextAlign.center),
          const SizedBox(height: 10),
          SelectableText(DreamWalletService.walletErrorMessage(ready.error),
            textAlign: TextAlign.center, style: const TextStyle(color: DreamColors.muted)),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => setState(() => _ready = _service.ensureWallet()), child: const Text('Retry')),
        ]),
      ));
      return ListView(padding: const EdgeInsets.all(20), children: [
        StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(stream: _wallet,
          builder: (context, snapshot) {
            if (snapshot.hasError) return SelectableText(
              DreamWalletService.walletErrorMessage(snapshot.error, stage: 'Firestore wallet'));
            final data = snapshot.data?.data();
            return data == null ? const LinearProgressIndicator() : _balance(data);
          }),
        const SizedBox(height: 22),
        Text('Generation prices', style: Theme.of(context).textTheme.titleLarge),
        _price(Icons.image_outlined, 'Dream Story', DreamWalletService.storyTokens),
        _price(Icons.movie_outlined, 'Dream Movie · 5 sec', DreamWalletService.movieTokens),
        const SizedBox(height: 12),
        const Text('Beta access: purchases and subscriptions are not available yet. New accounts receive 40 welcome tokens.',
          style: TextStyle(color: DreamColors.muted)),
        const SizedBox(height: 24),
        Text('Transaction history', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(stream: _history,
          builder: (context, snapshot) {
            if (snapshot.hasError) return SelectableText(
              DreamWalletService.walletErrorMessage(snapshot.error, stage: 'Transaction history'));
            if (!snapshot.hasData) return const LinearProgressIndicator();
            final docs = snapshot.data!.docs;
            if (docs.isEmpty) return const Text('No transactions yet.');
            return Column(children: docs.map((doc) => _entry(doc.data())).toList());
          }),
      ]);
    }),
  );
}

import 'dart:convert';
import 'package:carzzi/widgets/top_snackbar.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/app_colors.dart';
import '../core/form_validation.dart';
import '../services/ticket_service.dart';
import '../services/contact_details_service.dart';
import '../widgets/customer_drawer.dart';
import '../core/storage.dart';
import '../core/socket_sync.dart';
import '../services/socket_service.dart';
import '../state/auth_provider.dart';
import '../utils/auth_gate.dart';
import '../widgets/global_sync_refresh.dart';

class SupportPage extends StatefulWidget {
  const SupportPage({super.key});

  @override
  State<SupportPage> createState() => _SupportPageState();
}

class _SupportPageState extends State<SupportPage> {
  final _ticketService = TicketService();
  final _socketService = SocketService();
  final _contactDetailsService = ContactDetailsService();
  List<SupportTicket> _tickets = [];
  bool _loading = true;
  SupportTicket? _selectedTicket;
  final _replyController = TextEditingController();
  final _messagesScrollController = ScrollController();
  bool _isReplying = false;
  String? _currentUserId;
  ContactDetails? _contactDetails;

  Color get _accentPurple => const Color(0xFF3B82F6);
  Color get _accentBlue => const Color(0xFF22D3EE);

  @override
  void initState() {
    super.initState();
    _loadCurrentUser();
    _loadTickets();
    _initSocket();
    _loadContactDetails();
  }

  Future<void> _loadContactDetails({bool forceRefresh = false}) async {
    try {
      final details = await _contactDetailsService.getContactDetails(
        forceRefresh: forceRefresh,
      );
      if (mounted && details != null) {
        setState(() => _contactDetails = details);
      }
    } catch (_) {
      // Keep the static fallback values shown below on failure.
    }
  }

  @override
  void dispose() {
    if (_selectedTicket != null) {
      _socketService.leaveRoom('ticket_${_selectedTicket!.id}');
    }
    _socketService.off('ticketUpdated', _onTicketUpdated);
    _replyController.dispose();
    _messagesScrollController.dispose();
    super.dispose();
  }

  void _scrollMessagesToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_messagesScrollController.hasClients) return;
      _messagesScrollController.jumpTo(
        _messagesScrollController.position.maxScrollExtent,
      );
    });
  }

  void _initSocket() async {
    await _socketService.init();
    _socketService.on('ticketUpdated', _onTicketUpdated);
  }

  void _onTicketUpdated(dynamic data) {
    if (data == null) return;
    try {
      final mapData = data is Map<String, dynamic>
          ? data
          : Map<String, dynamic>.from(data as Map);
      final updatedTicket = SupportTicket.fromJson(mapData);

      // Verification: Only update if this ticket belongs to the user or they are admin
      // (The server already restricts this by room, but extra safety doesn't hurt)

      if (mounted) {
        setState(() {
          // Update the ticket in the list
          final index = _tickets.indexWhere((t) => t.id == updatedTicket.id);
          if (index != -1) {
            _tickets[index] = updatedTicket;
          } else {
            // If it's a new ticket and we are the owner, add it
            _tickets.insert(0, updatedTicket);
          }

          // If this is the currently selected ticket, update it too
          if (_selectedTicket != null &&
              _selectedTicket!.id == updatedTicket.id) {
            _selectedTicket = updatedTicket;
          }
        });
        // Refresh messages immediately if this ticket is open
        if (_selectedTicket != null &&
            _selectedTicket!.id == updatedTicket.id) {
          _loadTickets();
          _scrollMessagesToBottom();
        }
      }
    } catch (e) {
      // Silent catch
    }
  }

  void _selectTicket(SupportTicket ticket) {
    if (_selectedTicket != null) {
      _socketService.leaveRoom('ticket_${_selectedTicket!.id}');
    }
    setState(() => _selectedTicket = ticket);
    _socketService.joinRoom('ticket_${ticket.id}');
    _scrollMessagesToBottom();
  }

  Future<void> _loadCurrentUser() async {
    final userJson = await AppStorage().getUserJson();
    if (userJson != null) {
      final user = jsonDecode(userJson);
      if (mounted) {
        setState(() {
          _currentUserId = (user['_id'] ?? user['id'])?.toString();
        });
      }
    }
  }

  Future<void> _loadTickets() async {
    if (!context.read<AuthProvider>().isAuthenticated) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    setState(() => _loading = true);
    try {
      final tickets = await _ticketService.listMyTickets();
      if (mounted) {
        setState(() {
          _tickets = tickets;
          if (_selectedTicket != null) {
            _selectedTicket = tickets.firstWhere(
              (t) => t.id == _selectedTicket!.id,
              orElse: () => _selectedTicket!,
            );
          }
        });
      }
    } catch (e) {
      if (mounted) {
        showTopSnackBar(SnackBar(content: Text('Failed to load tickets: $e')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _handleReply() async {
    if (_selectedTicket == null) return;
    final messageError = FormValidation.validateChatMessage(
      _replyController.text,
    );
    if (messageError != null) {
      showTopSnackBar(SnackBar(content: Text(messageError)));
      return;
    }

    setState(() => _isReplying = true);
    try {
      await _ticketService.addMessage(
        _selectedTicket!.id,
        _replyController.text.trim(),
      );
      _replyController.clear();
      await _loadTickets();
      _scrollMessagesToBottom();
      if (mounted) {
        showTopSnackBar(const SnackBar(content: Text('Reply sent!')));
      }
    } catch (e) {
      if (mounted) {
        showTopSnackBar(SnackBar(content: Text('Failed to send reply: $e')));
      }
    } finally {
      if (mounted) setState(() => _isReplying = false);
    }
  }

  Future<void> _launchExternalUri(Uri uri) async {
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    } else if (mounted) {
      showTopSnackBar(SnackBar(content: Text('Could not open ${uri.scheme}')));
    }
  }

  Future<void> _createTicket() async {
    final loggedIn = await ensureLoggedIn(context);
    if (!loggedIn || !mounted) return;

    final subjectController = TextEditingController();
    final messageController = TextEditingController();
    final formKey = GlobalKey<FormState>();
    String category = 'General';

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => Container(
          decoration: BoxDecoration(
            color: Theme.of(context).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom,
            top: 20,
            left: 20,
            right: 20,
          ),
          child: Form(
            key: formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'New Support Ticket',
                  style: Theme.of(
                    context,
                  ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 20),
                TextFormField(
                  controller: subjectController,
                  maxLength: FormValidation.maxSubjectLength,
                  validator: FormValidation.validateSubject,
                  decoration: const InputDecoration(
                    labelText: 'Subject',
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: category,
                  decoration: const InputDecoration(
                    labelText: 'Category',
                    border: OutlineInputBorder(),
                  ),
                  items:
                      [
                            'Booking',
                            'Payment',
                            'Technical',
                            'General',
                            'Complaint',
                          ]
                          .map(
                            (e) => DropdownMenuItem(value: e, child: Text(e)),
                          )
                          .toList(),
                  onChanged: (v) => setModalState(() => category = v!),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: messageController,
                  maxLines: 4,
                  maxLength: FormValidation.maxTicketDescriptionLength,
                  validator: FormValidation.validateTicketMessage,
                  decoration: const InputDecoration(
                    labelText: 'Description',
                    border: OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () async {
                    if (!formKey.currentState!.validate()) return;
                    final subject = subjectController.text.trim();
                    final message = messageController.text.trim();
                    try {
                      await _ticketService.createTicket(
                        subject: subject,
                        message: message,
                        category: category,
                      );
                      if (context.mounted) Navigator.pop(context);
                      _loadTickets();
                    } catch (e) {
                      if (context.mounted) {
                        showTopSnackBar(SnackBar(content: Text('Error: $e')));
                      }
                    }
                  },
                  child: const Text('Submit Ticket'),
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final routeName = ModalRoute.of(context)?.settings.name;
    return GlobalSyncRefresh(
      entities: const [...SyncEntities.tickets, 'hero'],
      onSync: () {
        if (!_loading) _loadTickets();
        _loadContactDetails(forceRefresh: true);
      },
      child: PopScope(
        canPop: _selectedTicket == null && Navigator.of(context).canPop(),
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (_selectedTicket != null) {
            _socketService.leaveRoom('ticket_${_selectedTicket!.id}');
            setState(() => _selectedTicket = null);
            return;
          }
          Navigator.of(context).pop();
        },
        child: Scaffold(
          backgroundColor: isDark ? Colors.black : Colors.white,
          drawer: CustomerDrawer(currentRouteName: routeName),
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            centerTitle: true,
            leading: Builder(
              builder: (context) => Padding(
                padding: const EdgeInsets.all(8.0),
                child: _selectedTicket == null
                    ? Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isDark
                                ? Colors.white.withValues(alpha: 0.28)
                                : Colors.black.withValues(alpha: 0.16),
                            width: 1.0,
                          ),
                        ),
                        child: IconButton(
                          icon: Icon(
                            Icons.menu,
                            color: isDark ? Colors.white : Colors.black,
                          ),
                          tooltip: 'Menu',
                          onPressed: () => Scaffold.of(context).openDrawer(),
                        ),
                      )
                    : Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          color: isDark
                              ? Colors.white10
                              : Colors.black.withValues(alpha: 0.05),
                        ),
                        child: IconButton(
                          icon: const Icon(Icons.arrow_back),
                          color: isDark ? Colors.white : Colors.black,
                          onPressed: () {
                            if (_selectedTicket != null) {
                              _socketService.leaveRoom(
                                'ticket_${_selectedTicket!.id}',
                              );
                            }
                            setState(() => _selectedTicket = null);
                          },
                        ),
                      ),
              ),
            ),
            title: Text(
              _selectedTicket == null ? 'Support' : 'Ticket Details',
              style: TextStyle(
                color: isDark ? Colors.white : Colors.black,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          body: Stack(
            children: [
              if (isDark)
                Container(color: Colors.black)
              else
                Container(color: Colors.white),
              _selectedTicket != null
                  ? _buildTicketConversation(isDark)
                  : RefreshIndicator(
                      onRefresh: _loadTickets,
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 520),
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(16),
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? Colors.black
                                          : Colors.white,
                                      borderRadius: BorderRadius.circular(18),
                                      border: Border.all(
                                        color: isDark
                                            ? Colors.grey.shade900
                                            : const Color(0xFFE5E7EB),
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: isDark
                                              ? Colors.black.withValues(
                                                  alpha: 0.35,
                                                )
                                              : Colors.black.withValues(
                                                  alpha: 0.04,
                                                ),
                                          blurRadius: 16,
                                          offset: const Offset(0, 10),
                                        ),
                                      ],
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Row(
                                          children: [
                                            Container(
                                              width: 44,
                                              height: 44,
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(16),
                                                gradient: RadialGradient(
                                                  center: const Alignment(
                                                    0,
                                                    -0.2,
                                                  ),
                                                  colors: [
                                                    _accentBlue.withValues(
                                                      alpha: 0.85,
                                                    ),
                                                    _accentBlue.withValues(
                                                      alpha: 0.25,
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              child: const Icon(
                                                Icons.support_agent_outlined,
                                                color: Colors.white,
                                              ),
                                            ),
                                            const SizedBox(width: 12),
                                            Expanded(
                                              child: Text(
                                                'Need help?',
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .titleMedium
                                                    ?.copyWith(
                                                      fontWeight:
                                                          FontWeight.w900,
                                                      color: isDark
                                                          ? Colors.white
                                                          : const Color(
                                                              0xFF0F172A,
                                                            ),
                                                    ),
                                              ),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 8),
                                        Text(
                                          "We're here 24/7. You can share your issue and our team will assist you.",
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                color: isDark
                                                    ? Colors.white.withValues(
                                                        alpha: 0.8,
                                                      )
                                                    : Colors.black54,
                                              ),
                                        ),
                                        const SizedBox(height: 14),
                                        _SupportCardRow(
                                          icon: Icons.phone_outlined,
                                          title: 'Phone',
                                          subtitle:
                                              _contactDetails?.mobileNumber
                                                      .trim()
                                                      .isNotEmpty ==
                                                  true
                                              ? _contactDetails!.mobileNumber
                                              : '+91 8143404488',
                                          onTap: () => _launchExternalUri(
                                            Uri(
                                              scheme: 'tel',
                                              path:
                                                  (_contactDetails
                                                                  ?.mobileNumber
                                                                  .trim()
                                                                  .isNotEmpty ==
                                                              true
                                                          ? _contactDetails!
                                                                .mobileNumber
                                                          : '+91 8143404488')
                                                      .replaceAll(' ', ''),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        _SupportCardRow(
                                          icon: Icons.mail_outline,
                                          title: 'Email',
                                          subtitle:
                                              _contactDetails?.email
                                                      .trim()
                                                      .isNotEmpty ==
                                                  true
                                              ? _contactDetails!.email
                                              : 'support@carzzi.com',
                                          onTap: () => _launchExternalUri(
                                            Uri(
                                              scheme: 'mailto',
                                              path:
                                                  _contactDetails?.email
                                                          .trim()
                                                          .isNotEmpty ==
                                                      true
                                                  ? _contactDetails!.email
                                                  : 'support@carzzi.com',
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(height: 24),
                                  Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        'My Tickets',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge
                                            ?.copyWith(
                                              fontWeight: FontWeight.bold,
                                            ),
                                      ),
                                      TextButton.icon(
                                        onPressed: _createTicket,
                                        icon: const Icon(Icons.add),
                                        label: const Text('New Ticket'),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 12),
                                  if (_loading)
                                    const Center(
                                      child: CircularProgressIndicator(),
                                    )
                                  else if (_tickets.isEmpty)
                                    Container(
                                      padding: const EdgeInsets.all(32),
                                      decoration: BoxDecoration(
                                        color: isDark
                                            ? Colors.white.withValues(
                                                alpha: 0.04,
                                              )
                                            : Colors.grey[100],
                                        borderRadius: BorderRadius.circular(16),
                                      ),
                                      child: Column(
                                        children: [
                                          Icon(
                                            Icons.confirmation_number_outlined,
                                            size: 48,
                                            color: isDark
                                                ? Colors.white24
                                                : Colors.grey[400],
                                          ),
                                          const SizedBox(height: 16),
                                          Text(
                                            'No active tickets',
                                            style: TextStyle(
                                              color: isDark
                                                  ? Colors.white54
                                                  : Colors.black54,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else
                                    ..._tickets.map(
                                      (t) => InkWell(
                                        onTap: () => _selectTicket(t),
                                        child: _TicketCard(ticket: t),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTicketConversation(bool isDark) {
    if (_selectedTicket == null) return const SizedBox.shrink();

    return Column(
      children: [
        // Ticket Info Header
        Container(
          padding: const EdgeInsets.all(16),
          color: isDark ? Colors.white10 : Colors.black.withValues(alpha: 0.02),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    '#${_selectedTicket!.id.substring(_selectedTicket!.id.length - 6).toUpperCase()}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      color: Colors.grey,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: _getStatusColor(
                        _selectedTicket!.status,
                      ).withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _selectedTicket!.status,
                      style: TextStyle(
                        color: _getStatusColor(_selectedTicket!.status),
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                _selectedTicket!.subject,
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                ),
              ),
              Text(
                _selectedTicket!.category,
                style: const TextStyle(color: Colors.grey, fontSize: 14),
              ),
            ],
          ),
        ),

        // Messages
        Expanded(
          child: ListView.builder(
            controller: _messagesScrollController,
            padding: const EdgeInsets.all(16),
            itemCount: _selectedTicket!.messages.length,
            itemBuilder: (context, index) {
              final msg = _selectedTicket!.messages[index];
              final isAdmin = msg.senderRole == 'admin';
              final isStaff = msg.senderRole == 'staff';
              final isSelf = msg.senderId == _currentUserId;

              return Align(
                alignment: isSelf
                    ? Alignment.centerRight
                    : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(12),
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.of(context).size.width * 0.8,
                  ),
                  decoration: BoxDecoration(
                    color: isSelf
                        ? _accentPurple
                        : isAdmin
                        ? (isDark
                              ? Colors.blue[900]?.withValues(alpha: 0.3)
                              : Colors.blue[100])
                        : isStaff
                        ? (isDark
                              ? Colors.orange[900]?.withValues(alpha: 0.3)
                              : Colors.orange[100])
                        : (isDark ? Colors.white10 : Colors.grey[200]),
                    borderRadius: BorderRadius.only(
                      topLeft: const Radius.circular(16),
                      topRight: const Radius.circular(16),
                      bottomLeft: Radius.circular(isSelf ? 16 : 0),
                      bottomRight: Radius.circular(isSelf ? 0 : 16),
                    ),
                    border: (!isSelf && (isAdmin || isStaff))
                        ? Border.all(
                            color: isAdmin
                                ? Colors.blue.withValues(alpha: 0.3)
                                : Colors.orange.withValues(alpha: 0.3),
                          )
                        : null,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        msg.message,
                        style: TextStyle(
                          color: isSelf
                              ? Colors.white
                              : isAdmin
                              ? (isDark ? Colors.blue[100] : Colors.blue[900])
                              : isStaff
                              ? (isDark
                                    ? Colors.orange[100]
                                    : Colors.orange[900])
                              : (isDark ? Colors.white : Colors.black87),
                          fontWeight: (!isSelf && (isAdmin || isStaff))
                              ? FontWeight.w500
                              : FontWeight.normal,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!isSelf && isAdmin) ...[
                            const Icon(
                              Icons.verified_user,
                              size: 12,
                              color: Colors.blue,
                            ),
                            const SizedBox(width: 4),
                            const Text(
                              'Support Team • ',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.blue,
                              ),
                            ),
                          ],
                          if (!isSelf && isStaff) ...[
                            const Icon(
                              Icons.engineering,
                              size: 12,
                              color: Colors.orange,
                            ),
                            const SizedBox(width: 4),
                            const Text(
                              'Staff • ',
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.orange,
                              ),
                            ),
                          ],
                          Text(
                            _formatDate(msg.createdAt),
                            style: TextStyle(
                              fontSize: 10,
                              color: isSelf
                                  ? Colors.white70
                                  : (isDark ? Colors.white38 : Colors.black38),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),

        // Reply Input
        if (_selectedTicket!.status != 'Closed' &&
            _selectedTicket!.status != 'Resolved')
          Container(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 12,
              bottom: MediaQuery.of(context).padding.bottom + 12,
            ),
            decoration: BoxDecoration(
              color: isDark ? Colors.black : Colors.white,
              border: Border(
                top: BorderSide(
                  color: isDark ? Colors.white12 : Colors.grey[200]!,
                ),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _replyController,
                    maxLines: null,
                    maxLength: FormValidation.maxChatMessageLength,
                    decoration: InputDecoration(
                      hintText: 'Type your reply...',
                      counterText: '',
                      filled: true,
                      fillColor: isDark ? Colors.white10 : Colors.grey[100],
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(24),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _isReplying
                    ? const SizedBox(
                        width: 48,
                        height: 48,
                        child: Padding(
                          padding: EdgeInsets.all(12),
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      )
                    : Container(
                        decoration: BoxDecoration(
                          color: _accentPurple,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          icon: const Icon(Icons.send, color: Colors.white),
                          onPressed: _handleReply,
                        ),
                      ),
              ],
            ),
          ),
      ],
    );
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'Open':
        return AppColors.primaryBlue;
      case 'In Progress':
        return AppColors.warning;
      case 'Resolved':
        return AppColors.success;
      default:
        return AppColors.textMuted;
    }
  }

  String _formatDate(DateTime date) {
    return "${DateFormat('hh:mm a').format(date)} ${date.day}/${date.month}";
  }
}

class _TicketCard extends StatelessWidget {
  final SupportTicket ticket;

  const _TicketCard({required this.ticket});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    Color statusColor;
    switch (ticket.status) {
      case 'Open':
        statusColor = Colors.blue;
        break;
      case 'In Progress':
        statusColor = Colors.orange;
        break;
      case 'Resolved':
        statusColor = Colors.green;
        break;
      default:
        statusColor = Colors.grey;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.06) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.1)
              : Colors.grey[200]!,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  ticket.status,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                '#${ticket.id.substring(ticket.id.length - 6).toUpperCase()}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            ticket.subject,
            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
          ),
          const SizedBox(height: 4),
          Text(ticket.category, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          if (ticket.messages.isNotEmpty) ...[
            Builder(
              builder: (context) {
                final lastMsg = ticket.messages.last;
                final hasAdminReply =
                    lastMsg.senderRole == 'admin' ||
                    lastMsg.senderRole == 'staff';
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        lastMsg.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: isDark ? Colors.white70 : Colors.black87,
                          fontWeight: hasAdminReply
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                    if (hasAdminReply)
                      Container(
                        width: 10,
                        height: 10,
                        margin: const EdgeInsets.only(left: 8, top: 4),
                        decoration: const BoxDecoration(
                          color: Colors.blue,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ],
      ),
    );
  }
}

class _SupportCardRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;

  const _SupportCardRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isDark ? Colors.white.withValues(alpha: 0.04) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.08)
              : const Color(0xFFE5E7EB),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              gradient: LinearGradient(
                colors: [
                  scheme.primary.withValues(alpha: 0.96),
                  scheme.primary.withValues(alpha: 0.76),
                ],
              ),
            ),
            child: Icon(icon, color: scheme.onPrimary, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: isDark ? Colors.white : const Color(0xFF0F172A),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: isDark
                        ? Colors.white.withValues(alpha: 0.7)
                        : Colors.black54,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}

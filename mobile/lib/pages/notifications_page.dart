import 'package:flutter/material.dart';
import 'package:carzzi/widgets/top_snackbar.dart';
import 'package:provider/provider.dart';

import '../core/app_colors.dart';
import '../core/api_client.dart';
import '../core/env.dart';
import '../services/notification_service.dart';
import '../core/socket_sync.dart';
import '../state/auth_provider.dart';
import '../widgets/global_sync_refresh.dart';
import '../widgets/guest_login_prompt.dart';

class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

class _NotificationsPageState extends State<NotificationsPage> {
  final _service = NotificationService();
  final _api = ApiClient();
  bool _loading = false;
  String? _error;
  List<NotificationItem> _items = [];
  final Set<String> _approvalActionLoading = {};
  final Set<String> _approvalActionHandled = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await _service.listMyNotifications();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e is ApiException ? e.message : e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _handleMarkAsRead(NotificationItem item) async {
    if (item.isRead) return;
    try {
      await _service.markAsRead(item.id);
      if (!mounted) return;
      setState(() {
        _items = _items
            .map(
              (n) => n.id == item.id
                  ? NotificationItem(
                      id: n.id,
                      title: n.title,
                      message: n.message,
                      type: n.type,
                      dataType: n.dataType,
                      isRead: true,
                      createdAt: n.createdAt,
                      bookingId: n.bookingId,
                      approvalId: n.approvalId,
                    )
                  : n,
            )
            .toList();
        _approvalActionHandled.add(item.id);
      });
    } catch (_) {}
  }

  Future<void> _handleDelete(NotificationItem item) async {
    final originalItems = List<NotificationItem>.from(_items);
    setState(() {
      _items.removeWhere((n) => n.id == item.id);
    });

    try {
      await _service.deleteNotification(item.id);
      if (!mounted) return;
      showTopSnackBar(
        const SnackBar(
          content: Text('Notification deleted'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _items = originalItems;
      });
      showTopSnackBar(
        SnackBar(
          content: Text('Failed to delete notification: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _handleClearAll() async {
    final originalItems = List<NotificationItem>.from(_items);
    setState(() {
      _items = [];
    });

    try {
      await _service.clearAll();
      if (!mounted) return;
      showTopSnackBar(
        const SnackBar(
          content: Text('All notifications cleared'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _items = originalItems;
      });
      showTopSnackBar(
        SnackBar(
          content: Text('Failed to clear notifications: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _openNotification(NotificationItem item) async {
    await _handleMarkAsRead(item);
    if (!mounted) return;
    if (item.bookingId != null && item.bookingId!.isNotEmpty) {
      Navigator.pushNamed(context, '/track', arguments: item.bookingId);
      return;
    }
    if (item.type == 'payment') {
      Navigator.pushNamed(context, '/payments');
      return;
    }
    if (item.type == 'support') {
      Navigator.pushNamed(context, '/support');
      return;
    }
  }

  bool _isApprovalRequest(NotificationItem item) {
    final type = (item.dataType ?? item.type).toLowerCase();
    return type == 'approval_request' ||
        type == 'approval' ||
        type == 'merchant_approval';
  }

  String? _resolveApprovalImageUrl(String? imagePath) {
    if (imagePath == null || imagePath.isEmpty) return null;
    final value = imagePath.trim();
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return value;
    }
    if (value.startsWith('/uploads/')) return '${Env.baseUrl}$value';
    if (value.startsWith('uploads/')) return '${Env.baseUrl}/$value';
    return '${Env.baseUrl}/uploads/$value';
  }

  Future<void> _handleApprovalAction(
    NotificationItem item,
    String status,
  ) async {
    final approvalId = item.approvalId;
    if (approvalId == null || approvalId.isEmpty) return;
    if (_approvalActionLoading.contains(item.id)) return;

    final navigator = Navigator.of(context);
    setState(() => _approvalActionLoading.add(item.id));
    try {
      await _api.putAny('/approvals/$approvalId', body: {'status': status});
      await _handleMarkAsRead(item);
      if (!context.mounted) return;
      showTopSnackBar(
        SnackBar(
          content: Text(
            status == 'Approved'
                ? 'Approval request approved.'
                : 'Approval request rejected.',
          ),
          backgroundColor: status == 'Approved' ? Colors.green : Colors.red,
        ),
      );
      if (item.bookingId != null && item.bookingId!.isNotEmpty) {
        if (!context.mounted) return;
        navigator.pushNamed('/track', arguments: item.bookingId);
      } else {
        _load();
      }
    } catch (e) {
      final message = e is ApiException ? e.message : e.toString();
      final alreadyResolved =
          message.toLowerCase().contains('already resolved') ||
          message.toLowerCase().contains('already') &&
              message.toLowerCase().contains('resolved');
      if (alreadyResolved) {
        await _handleMarkAsRead(item);
      }
      if (!context.mounted) return;
      showTopSnackBar(
        SnackBar(
          content: Text(
            alreadyResolved
                ? 'This approval is already resolved.'
                : (e is ApiException
                      ? e.message
                      : 'Failed to update approval request.'),
          ),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _approvalActionLoading.remove(item.id));
      }
    }
  }

  Color _typeColor(String type) {
    switch (type) {
      case 'success':
        return AppColors.success;
      case 'warning':
        return AppColors.warning;
      case 'error':
        return AppColors.error;
      case 'support':
      case 'ticket_reply':
        return Colors.teal;
      default:
        return AppColors.primaryBlue;
    }
  }

  IconData _typeIcon(String type) {
    switch (type) {
      case 'success':
        return Icons.check_circle_outline;
      case 'warning':
        return Icons.warning_amber_rounded;
      case 'error':
        return Icons.error_outline;
      case 'support':
      case 'ticket_reply':
        return Icons.support_agent;
      default:
        return Icons.notifications_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    return GlobalSyncRefresh(
      entities: SyncEntities.notifications,
      onSync: () {
        if (!_loading) _load();
      },
      child: Builder(builder: (context) {
        final isDark = Theme.of(context).brightness == Brightness.dark;
        return Scaffold(
      backgroundColor: isDark ? AppColors.backgroundPrimary : Colors.white,
      appBar: AppBar(
        centerTitle: true,
        title: Text(
          'Notifications',
          style: TextStyle(
            color: isDark ? Colors.white : Colors.black,
            fontWeight: FontWeight.bold,
          ),
        ),
        backgroundColor: Colors.transparent,
        iconTheme: IconThemeData(color: isDark ? Colors.white : Colors.black),
        elevation: 0,
        actions: [
          if (_items.isNotEmpty)
            TextButton(
              onPressed: _handleClearAll,
              child: const Text(
                'Clear All',
                style: TextStyle(
                  color: AppColors.primaryBlue,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: !context.watch<AuthProvider>().isAuthenticated
          ? const GuestLoginPrompt(
              title: 'Notifications',
              message: 'Log in to see booking updates and alerts.',
            )
          : RefreshIndicator(
        onRefresh: _load,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
            ? ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      children: [
                        const Icon(
                          Icons.error_outline,
                          size: 48,
                          color: AppColors.error,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: AppColors.textPrimary),
                        ),
                        const SizedBox(height: 16),
                        OutlinedButton(
                          onPressed: _load,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : _items.isEmpty
            ? ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 64),
                    child: Column(
                      children: [
                        Icon(
                          Icons.notifications_none_outlined,
                          size: 64,
                          color: AppColors.textMuted.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 16),
                        const Text(
                          'No notifications yet',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ],
              )
            : ListView.separated(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                itemBuilder: (context, index) {
                  final item = _items[index];
                  final color = _typeColor(item.type);
                  return Dismissible(
                    key: Key('notif_${item.id}'),
                    direction: DismissDirection.horizontal,
                    background: Container(
                      alignment: Alignment.centerLeft,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.delete_outline,
                        color: Colors.redAccent,
                      ),
                    ),
                    secondaryBackground: Container(
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      decoration: BoxDecoration(
                        color: Colors.redAccent.withValues(alpha: 0.2),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.delete_outline,
                        color: Colors.redAccent,
                      ),
                    ),
                    onDismissed: (direction) => _handleDelete(item),
                    child: InkWell(
                      onTap: () => _openNotification(item),
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        decoration: BoxDecoration(
                          color: AppColors.backgroundSecondary,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: item.isRead
                                ? AppColors.borderColor
                                : color.withValues(alpha: 0.3),
                            width: item.isRead ? 1 : 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.4),
                              blurRadius: 12,
                              offset: const Offset(0, 4),
                            ),
                          ],
                        ),
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: color.withValues(alpha: 0.2),
                                ),
                              ),
                              child: Icon(
                                _typeIcon(item.type),
                                color: color,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: Theme.of(context)
                                              .textTheme
                                              .titleMedium
                                              ?.copyWith(
                                                fontWeight: item.isRead
                                                    ? FontWeight.w600
                                                    : FontWeight.w800,
                                                color: item.isRead
                                                    ? AppColors.textSecondary
                                                    : AppColors.textPrimary,
                                              ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        '${item.createdAt.hour.toString().padLeft(2, '0')}:${item.createdAt.minute.toString().padLeft(2, '0')}',
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    item.message,
                                    maxLines: 4,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodyMedium
                                        ?.copyWith(
                                          color: item.isRead
                                              ? AppColors.textMuted
                                              : AppColors.textSecondary,
                                        ),
                                  ),
                                  if (_isApprovalRequest(item) &&
                                      item.partName != null &&
                                      item.partName!.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      'Part: ${item.partName}',
                                      style: const TextStyle(
                                        color: AppColors.textPrimary,
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13,
                                      ),
                                    ),
                                    if (item.quantity != null)
                                      Text(
                                        'Qty: ${item.quantity}'
                                        '${item.unitPrice != null ? ' · ₹${item.unitPrice!.toStringAsFixed(0)} each' : ''}'
                                        '${item.totalAmount != null ? ' · Total: ₹${item.totalAmount!.toStringAsFixed(0)}' : ''}',
                                        style: const TextStyle(
                                          color: AppColors.textSecondary,
                                          fontSize: 12,
                                        ),
                                      ),
                                  ],
                                  if (_isApprovalRequest(item)) ...[
                                    Builder(
                                      builder: (context) {
                                        final imageUrl = _resolveApprovalImageUrl(
                                          item.approvalImage,
                                        );
                                        if (imageUrl == null) {
                                          return const SizedBox.shrink();
                                        }
                                        return Padding(
                                          padding: const EdgeInsets.only(top: 10),
                                          child: ClipRRect(
                                            borderRadius: BorderRadius.circular(10),
                                            child: Image.network(
                                              imageUrl,
                                              height: 120,
                                              width: double.infinity,
                                              fit: BoxFit.cover,
                                              errorBuilder: (_, _, _) => Container(
                                                height: 120,
                                                color: Colors.grey.shade100,
                                                alignment: Alignment.center,
                                                child: const Icon(Icons.broken_image, color: Colors.grey),
                                              ),
                                              loadingBuilder: (context, child, progress) {
                                                if (progress == null) return child;
                                                return Container(
                                                  height: 120,
                                                  color: Colors.grey.shade100,
                                                  alignment: Alignment.center,
                                                  child: const SizedBox(
                                                    width: 24,
                                                    height: 24,
                                                    child: CircularProgressIndicator(strokeWidth: 2),
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  ],
                                  if (_isApprovalRequest(item) &&
                                      item.approvalId != null &&
                                      item.approvalId!.isNotEmpty &&
                                      !item.isRead &&
                                      !_approvalActionHandled.contains(
                                        item.id,
                                      )) ...[
                                    const SizedBox(height: 10),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: OutlinedButton(
                                            onPressed:
                                                _approvalActionLoading.contains(
                                                  item.id,
                                                )
                                                ? null
                                                : () => _handleApprovalAction(
                                                    item,
                                                    'Rejected',
                                                  ),
                                            style: OutlinedButton.styleFrom(
                                              foregroundColor: Colors.redAccent,
                                              side: const BorderSide(
                                                color: Colors.redAccent,
                                              ),
                                            ),
                                            child: const Text('Reject'),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: ElevatedButton(
                                            onPressed:
                                                _approvalActionLoading.contains(
                                                  item.id,
                                                )
                                                ? null
                                                : () => _handleApprovalAction(
                                                    item,
                                                    'Approved',
                                                  ),
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor:
                                                  AppColors.primaryBlue,
                                              foregroundColor: Colors.white,
                                            ),
                                            child:
                                                _approvalActionLoading.contains(
                                                  item.id,
                                                )
                                                ? const SizedBox(
                                                    width: 16,
                                                    height: 16,
                                                    child:
                                                        CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                          color: Colors.white,
                                                        ),
                                                  )
                                                : const Text('Accept'),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (!item.isRead) ...[
                              const SizedBox(width: 8),
                              Container(
                                width: 8,
                                height: 8,
                                margin: const EdgeInsets.only(top: 4),
                                decoration: BoxDecoration(
                                  color: color,
                                  shape: BoxShape.circle,
                                  boxShadow: [
                                    BoxShadow(
                                      color: color.withValues(alpha: 0.5),
                                      blurRadius: 4,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  );
                },
                separatorBuilder: (context, index) =>
                    const SizedBox(height: 12),
                itemCount: _items.length,
              ),
      ),
    );
      }),
    );
  }
}

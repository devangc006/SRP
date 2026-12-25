// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import '../domain/labels.dart';
import '../domain/script_models.dart';

class ScriptEditorDialog extends StatefulWidget {
  final RecordingScript script;

  const ScriptEditorDialog({super.key, required this.script});

  @override
  State<ScriptEditorDialog> createState() => _ScriptEditorDialogState();
}

class _ScriptEditorDialogState extends State<ScriptEditorDialog> {
  late TextEditingController _nameController;
  late List<ScriptSegment> _segments;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.script.name);
    _segments = List<ScriptSegment>.from(widget.script.segments);
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Guided Script'),
      content: SizedBox(
        width: double.maxFinite,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'Script Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              ...List.generate(_segments.length, (idx) {
                final seg = _segments[idx];
                return Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 3,
                          child: DropdownButtonFormField<int>(
                            initialValue: seg.fineCode,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Activity',
                              isDense: true,
                            ),
                            items: ActivityLabel.allActivities
                                .map((a) => DropdownMenuItem(
                                      value: a.fine,
                                      child: Text(a.shortName),
                                    ))
                                .toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setState(() {
                                  _segments[idx] = ScriptSegment(
                                    fineCode: val,
                                    durationSec: seg.durationSec,
                                  );
                                });
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: TextFormField(
                            initialValue: seg.durationSec.toString(),
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Sec',
                              isDense: true,
                            ),
                            onChanged: (val) {
                              final parsed = int.tryParse(val);
                              if (parsed != null && parsed > 0) {
                                _segments[idx] = ScriptSegment(
                                  fineCode: seg.fineCode,
                                  durationSec: parsed,
                                );
                              }
                            },
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                          onPressed: _segments.length > 1
                              ? () => setState(() => _segments.removeAt(idx))
                              : null,
                        ),
                      ],
                    ),
                  ),
                );
              }),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() {
                    _segments.add(const ScriptSegment(fineCode: 5, durationSec: 60));
                  });
                },
                icon: const Icon(Icons.add),
                label: const Text('Add Segment'),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: () {
            final updated = RecordingScript(
              id: widget.script.id,
              name: _nameController.text.trim().isEmpty
                  ? widget.script.name
                  : _nameController.text.trim(),
              segments: _segments,
              gapSec: widget.script.gapSec,
            );
            Navigator.pop(context, updated);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

import 'dart:io';

import 'package:cancha_cash/screens/armar_equipos_screen.dart';
import 'package:cancha_cash/screens/reporte_evento_screen.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/constantes.dart';
import '../providers/asistencias_provider.dart';
import '../providers/caja_chica_provider.dart';
import '../providers/eventos_pendientes_provider.dart';
import '../providers/ligas_provider.dart';
import '../providers/jugadores_provider.dart';
import '../models/jugador.dart';
import '../providers/repository_providers.dart';
import '../models/evento_fecha.dart';
import 'dart:convert';

import '../services/backend_api.dart';
import '../providers/eventos_provider.dart';
import '../providers/reportes_provider.dart';

class EventoDetalleScreen extends ConsumerStatefulWidget {
  final int eventoId;

  const EventoDetalleScreen({super.key, required this.eventoId});

  @override
  ConsumerState<EventoDetalleScreen> createState() =>
      _EventoDetalleScreenState();
}

class _EventoDetalleScreenState extends ConsumerState<EventoDetalleScreen>
    with SingleTickerProviderStateMixin {
  int get eventoId => widget.eventoId;

  late final TabController _tabController;
  // Qué tan "encogido" está el QR (0 = tamaño completo arriba de la lista,
  // 1 = chiquito) — se actualiza con el scroll de la lista que esté activa.
  double _factorEncogidoQr = 0;
  int _indiceTabAnterior = 0;
  static const double _umbralEncogerQr = 100.0;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    // Al cambiar de pestaña (Pagaron/Faltan) cada lista arranca arriba de
    // nuevo, así que el QR vuelve a su tamaño completo.
    _tabController.addListener(() {
      if (_tabController.index != _indiceTabAnterior) {
        _indiceTabAnterior = _tabController.index;
        setState(() => _factorEncogidoQr = 0);
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _subirQr(BuildContext context, WidgetRef ref) async {
    final origen = await showModalBottomSheet<ImageSource>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('Elegir de la galería'),
              onTap: () => Navigator.pop(context, ImageSource.gallery),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera),
              title: const Text('Sacar una foto'),
              onTap: () => Navigator.pop(context, ImageSource.camera),
            ),
          ],
        ),
      ),
    );
    if (origen == null) return;

    final archivo = await ImagePicker().pickImage(
      source: origen,
      imageQuality: 85,
      maxWidth: 1000,
      maxHeight: 1000,
    );
    if (archivo == null) return;

    final docsDir = await getApplicationDocumentsDirectory();
    final destino = p.join(docsDir.path, 'qr_evento_$eventoId.jpg');
    await File(archivo.path).copy(destino);

    await ref
        .read(eventoFechaRepositoryProvider)
        .actualizarQr(eventoId, destino);
    ref.invalidate(eventoFechaProvider(eventoId));

    try {
      final evento = await ref
          .read(eventoFechaRepositoryProvider)
          .obtenerPorId(eventoId);
      if (evento?.uuid != null && evento?.adminToken != null) {
        final bytes = await File(archivo.path).readAsBytes();
        final mime = _mimeDesdeRuta(archivo.path);
        final datos = base64Encode(bytes);
        await BackendApi().subirQr(
          eventoIdBackend: evento!.uuid!,
          adminToken: evento.adminToken!,
          qrBase64: 'data:$mime;base64,$datos',
        );
      }
    } catch (e) {
      debugPrint('No se pudo subir el QR al backend: $e');
    }
  }

  String _mimeDesdeRuta(String ruta) {
    final ext = ruta.toLowerCase();
    if (ext.endsWith('.png')) return 'image/png';
    if (ext.endsWith('.webp')) return 'image/webp';
    return 'image/jpeg';
  }

  void _verQrCompleto(BuildContext context, String path) {
    showDialog(
      context: context,
      builder: (context) => Dialog(child: Image.file(File(path))),
    );
  }

  /// Menú que sale al tocar la imagen del QR — mostrarlo grande en
  /// pantalla (para cobrar sin tener que abrir la app del banco) o
  /// cambiarlo por uno nuevo.
  Future<void> _mostrarMenuQr(
    BuildContext context,
    WidgetRef ref,
    String qrPath,
  ) async {
    final opcion = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.fullscreen),
              title: const Text('Mostrar en pantalla completa'),
              onTap: () => Navigator.pop(context, 'completa'),
            ),
            ListTile(
              leading: const Icon(Icons.qr_code_2),
              title: const Text('Cambiar QR'),
              onTap: () => Navigator.pop(context, 'cambiar'),
            ),
          ],
        ),
      ),
    );

    if (!context.mounted) return;
    if (opcion == 'completa') {
      _verQrCompleto(context, qrPath);
    } else if (opcion == 'cambiar') {
      await _subirQr(context, ref);
    }
  }

  /// [factorEncogido] va de 0 (tamaño completo) a 1 (chiquito) — se achica
  /// a medida que el organizador scrollea la lista de abajo, y vuelve a su
  /// tamaño completo cuando la lista vuelve al principio.
  Widget _tarjetaQr(
    BuildContext context,
    WidgetRef ref,
    String? qrPath,
    double factorEncogido,
  ) {
    // Ahora sí se va hasta 0 — la imagen desaparece del todo al scrollear,
    // no queda chiquita ocupando espacio.
    final alturaImagen = 160 * (1 - factorEncogido);
    final mostrarTextoCompleto = factorEncogido < 0.5;

    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: qrPath == null
            ? OutlinedButton.icon(
                onPressed: () => _subirQr(context, ref),
                icon: const Icon(Icons.qr_code_2),
                label: const Text('Subir QR de cobro'),
              )
            : AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOut,
                child: Column(
                  children: [
                    GestureDetector(
                      onTap: () => _mostrarMenuQr(context, ref, qrPath),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOut,
                        height: alturaImagen,
                        child: Image.file(File(qrPath), height: alturaImagen),
                      ),
                    ),
                    if (mostrarTextoCompleto)
                      TextButton(
                        onPressed: () => _subirQr(context, ref),
                        child: const Text('Cambiar QR'),
                      )
                    else
                      TextButton.icon(
                        onPressed: () => _mostrarMenuQr(context, ref, qrPath),
                        icon: const Icon(Icons.qr_code_2, size: 16),
                        label: const Text('QR', style: TextStyle(fontSize: 12)),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                  ],
                ),
              ),
      ),
    );
  }

  Future<void> _mostrarDialogoAgregarJugador(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final opcion = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Añadir jugador en cancha'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'nuevo'),
            child: const Row(
              children: [
                Icon(Icons.person_add_alt_1),
                SizedBox(width: 12),
                Text('Nuevo jugador'),
              ],
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, 'existente'),
            child: const Row(
              children: [
                Icon(Icons.search),
                SizedBox(width: 12),
                Text('Ya registrado'),
              ],
            ),
          ),
        ],
      ),
    );

    if (!context.mounted) return;
    if (opcion == 'nuevo') {
      await _agregarJugadorNuevo(context, ref);
    } else if (opcion == 'existente') {
      await _agregarJugadorExistente(context, ref);
    }
  }

  Future<void> _agregarJugadorNuevo(BuildContext context, WidgetRef ref) async {
    final controlador = TextEditingController();

    final nombre = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Nuevo jugador'),
        content: TextField(
          controller: controlador,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Nombre del jugador'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controlador.text.trim()),
            child: const Text('Añadir'),
          ),
        ],
      ),
    );

    if (nombre != null && nombre.isNotEmpty) {
      await ref
          .read(asistenciasProvider(eventoId).notifier)
          .agregarJugador(nombre);
    }
  }

  /// Busca entre los jugadores que ya están en el directorio (de otros
  /// partidos) para añadir a alguien que llegó a último momento sin
  /// crearle un registro nuevo y duplicado.
  Future<void> _agregarJugadorExistente(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final todos = ref.read(jugadoresProvider);
    final yaInscritos = ref
        .read(asistenciasProvider(eventoId))
        .map((a) => a['jugador_id'] as int)
        .toSet();
    final candidatos = todos
        .where((j) => !yaInscritos.contains(j.id))
        .toList();

    final busquedaControlador = TextEditingController();

    final jugadorId = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) {
          final filtro = busquedaControlador.text.trim().toLowerCase();
          final filtrados = filtro.isEmpty
              ? candidatos
              : candidatos
                    .where((j) => j.nombre.toLowerCase().contains(filtro))
                    .toList();

          return AlertDialog(
            title: const Text('Elegir jugador ya registrado'),
            content: SizedBox(
              width: double.maxFinite,
              height: 320,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: busquedaControlador,
                    autofocus: true,
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search),
                      hintText: 'Buscar por nombre',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtrados.isEmpty
                        ? const Center(child: Text('Sin resultados'))
                        : ListView.builder(
                            shrinkWrap: true,
                            itemCount: filtrados.length,
                            itemBuilder: (context, i) => ListTile(
                              leading: const CircleAvatar(
                                child: Icon(Icons.person),
                              ),
                              title: Text(filtrados[i].nombre),
                              onTap: () =>
                                  Navigator.pop(context, filtrados[i].id),
                            ),
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancelar'),
              ),
            ],
          );
        },
      ),
    );

    if (jugadorId == null || !context.mounted) return;

    final agregado = await ref
        .read(asistenciasProvider(eventoId).notifier)
        .agregarJugadorExistente(jugadorId);

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            agregado ? 'Jugador añadido' : 'Ese jugador ya estaba en el partido',
          ),
        ),
      );
    }
  }

  /// Después de sincronizar pueden quedar dos jugadores con el mismo
  /// celular (la misma persona con otro nombre en la web). Se lo
  /// pregunta a mano, uno por uno, y fusiona con [JugadoresNotifier.fusionar].
  Future<void> _resolverDuplicadosCelular(
    BuildContext context,
    WidgetRef ref,
    List<List<Jugador>> grupos,
  ) async {
    for (final grupo in grupos) {
      if (!context.mounted) return;

      final elegidoId = await showDialog<int>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Posible jugador duplicado'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'El número ${grupo.first.celular} está anotado con '
                '${grupo.length} nombres distintos. ¿Con cuál nos quedamos?',
              ),
              const SizedBox(height: 12),
              for (final jugador in grupo)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.person),
                  title: Text(jugador.nombre),
                  onTap: () => Navigator.pop(context, jugador.id),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Ahora no'),
            ),
          ],
        ),
      );

      if (elegidoId == null || !context.mounted) continue;

      for (final jugador in grupo) {
        if (jugador.id == elegidoId) continue;
        await ref
            .read(jugadoresProvider.notifier)
            .fusionar(idOrigen: jugador.id!, idDestino: elegidoId);
      }

      if (context.mounted) {
        final nombreElegido = grupo
            .firstWhere((j) => j.id == elegidoId)
            .nombre;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Jugadores fusionados en "$nombreElegido"')),
        );
      }
    }
  }

  Future<void> _mostrarDialogoEditarTitulo(
    BuildContext context,
    WidgetRef ref,
    EventoFecha? evento,
  ) async {
    if (evento == null) return;
    final controlador = TextEditingController(text: evento.titulo ?? '');

    final nuevoTitulo = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Editar nombre del partido'),
        content: TextField(
          controller: controlador,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Ej: Bajo Llojeta'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controlador.text.trim()),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );

    if (nuevoTitulo == null) return;

    final valor = nuevoTitulo.isEmpty ? null : nuevoTitulo;
    await ref
        .read(eventoFechaRepositoryProvider)
        .actualizarTitulo(eventoId, valor);
    ref.invalidate(eventoFechaProvider(eventoId));

    // Mismo patron best-effort que la ubicacion: local primero, backend
    // despues si hay internet.
    if (valor != null) {
      try {
        if (evento.uuid != null && evento.adminToken != null) {
          await BackendApi().actualizarTitulo(
            eventoIdBackend: evento.uuid!,
            adminToken: evento.adminToken!,
            titulo: valor,
          );
        }
      } catch (e) {
        debugPrint('No se pudo actualizar el titulo en el backend: $e');
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Se guardó local, pero no se pudo subir al backend — reintenta cuando tengas internet.',
              ),
            ),
          );
        }
      }
    }
  }

  Future<void> _mostrarDialogoEditarUbicacion(
    BuildContext context,
    WidgetRef ref,
    EventoFecha? evento,
  ) async {
    if (evento == null) return;
    final controlador = TextEditingController(text: evento.ubicacionUrl ?? '');

    final nuevaUbicacion = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ubicación en Maps'),
        content: TextField(
          controller: controlador,
          autofocus: true,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            hintText: 'Pega el link que te da "Compartir" en Google Maps',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controlador.text.trim()),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );

    if (nuevaUbicacion == null) return;

    final valor = nuevaUbicacion.isEmpty ? null : nuevaUbicacion;
    await ref
        .read(eventoFechaRepositoryProvider)
        .actualizarUbicacion(eventoId, valor);
    ref.invalidate(eventoFechaProvider(eventoId));

    // Mismo patron que subir el QR: se guarda local primero (nunca falla),
    // y el envio al backend es best-effort — si no hay internet ahora, el
    // dato local queda igual y se puede reintentar guardando de nuevo.
    if (valor != null) {
      try {
        if (evento.uuid != null && evento.adminToken != null) {
          await BackendApi().actualizarUbicacion(
            eventoIdBackend: evento.uuid!,
            adminToken: evento.adminToken!,
            ubicacionUrl: valor,
          );
        }
      } catch (e) {
        debugPrint('No se pudo actualizar la ubicacion en el backend: $e');
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Se guardó local, pero no se pudo subir al backend — reintenta cuando tengas internet.',
              ),
            ),
          );
        }
      }
    }
  }

  Future<void> _mostrarDialogoEditarCuota(
    BuildContext context,
    WidgetRef ref,
    EventoFecha? evento,
  ) async {
    if (evento == null) return;
    final controlador = TextEditingController(
      text: evento.cuotaPorPersona != null
          ? evento.cuotaPorPersona!.toStringAsFixed(0)
          : '',
    );

    final resultado = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cuota por persona'),
        content: TextField(
          controller: controlador,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            hintText: 'Vacío = sin cuota fija (carga el monto a mano)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controlador.text.trim()),
            child: const Text('Guardar'),
          ),
        ],
      ),
    );

    if (resultado != null) {
      final nuevaCuota = resultado.isEmpty ? null : double.tryParse(resultado);
      await ref
          .read(eventoFechaRepositoryProvider)
          .actualizarCuota(eventoId, nuevaCuota);
      ref.invalidate(eventoFechaProvider(eventoId));
      await ref.read(morososProvider.notifier).cargar();
    }
  }

  Future<void> _mostrarDialogoPago(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> fila, {
    double? cuotaPorPersona,
  }) async {
    final montoPagadoActual = (fila['monto_pagado'] as num).toDouble();
    final montoSugerido = montoPagadoActual > 0
        ? montoPagadoActual
        : (cuotaPorPersona ?? 0);
    final montoControlador = TextEditingController(
      text: montoSugerido > 0 ? montoSugerido.toStringAsFixed(0) : '',
    );
    String metodo = (fila['metodo_pago_sugerido'] as String?) ?? MetodoPago.qr;

    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text('Pago de ${fila['nombre_jugador']}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: montoControlador,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Monto'),
              ),
              const SizedBox(height: 12),
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: MetodoPago.qr, label: Text('QR')),
                  ButtonSegment(
                    value: MetodoPago.efectivo,
                    label: Text('Efectivo'),
                  ),
                ],
                selected: {metodo},
                onSelectionChanged: (nuevo) =>
                    setState(() => metodo = nuevo.first),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Confirmar'),
            ),
          ],
        ),
      ),
    );

    final monto = double.tryParse(montoControlador.text);
    if (confirmado == true && monto != null) {
      await ref
          .read(asistenciasProvider(eventoId).notifier)
          .marcarPagado(fila['id'] as int, monto: monto, metodo: metodo);
    }
  }

  Future<bool> _confirmarEliminarAsistencia(
    BuildContext context,
    String nombre,
  ) async {
    final confirmado = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Borrar inscripción?'),
        content: Text('Se va a borrar a "$nombre" de este partido.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('Borrar'),
          ),
        ],
      ),
    );
    return confirmado ?? false;
  }

  void _compartir(BuildContext context, EventoFecha? evento) {
    final link = evento?.linkPublico;
    if (link == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Este partido todavía no tiene link generado.'),
        ),
      );
      return;
    }
    Share.share('¡Vengan a jugar! Confirma tu asistencia acá: $link');
  }

  // Animación corta de "listo" antes de ir al reporte al cerrar
  Future<void> _mostrarAnimacionListo(BuildContext context) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => Center(
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 0, end: 1),
          duration: const Duration(milliseconds: 400),
          curve: Curves.elasticOut,
          builder: (context, valor, child) =>
              Transform.scale(scale: valor, child: child),
          child: Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary,
              shape: BoxShape.circle,
            ),
            child: const Icon(Icons.check, color: Colors.white, size: 48),
          ),
        ),
      ),
    );
    await Future.delayed(const Duration(milliseconds: 700));
    if (context.mounted) Navigator.pop(context);
  }

  Future<void> _cerrarPartido(BuildContext context, WidgetRef ref) async {
    final resumen = ref.read(cajaChicaProvider(eventoId));
    final evento = await ref
        .read(eventoFechaRepositoryProvider)
        .obtenerPorId(eventoId);
    if (evento == null) return;
    if (!context.mounted) return;

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Cerrar partido?'),
        content: Text(
          resumen.excedente > 0
              ? 'Se va a sumar ${resumen.excedente.toStringAsFixed(0)} al fondo de la liga.'
              : resumen.deficit > 0
              ? 'Faltaron ${resumen.deficit.toStringAsFixed(0)} — se van a sacar de la caja chica de la liga (puede quedar en negativo; se repone con la cuota del próximo partido).'
              : 'Las cuentas cerraron exactas, no hubo excedente ni faltante.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Cerrar'),
          ),
        ],
      ),
    );

    if (confirmar == true) {
      await ref
          .read(eventoFechaRepositoryProvider)
          .finalizarConExcedente(
            eventoId: eventoId,
            ligaId: evento.ligaId,
            excedente: resumen.excedente,
            deficit: resumen.deficit,
          );
      ref.invalidate(eventoFechaProvider(eventoId));
      await ref.read(ligasProvider.notifier).cargar();
      await ref.read(eventosPendientesProvider.notifier).cargar();
      await ref.read(eventosPorLigaProvider(evento.ligaId).notifier).cargar();

      // Best-effort: si esto no llega (sin internet, etc.), el partido
      // ya quedo cerrado local igual — el link publico se cierra en el
      // siguiente intento (o la proxima vez que abras este partido).
      if (evento.uuid != null && evento.adminToken != null) {
        try {
          await BackendApi().cerrarEvento(
            eventoIdBackend: evento.uuid!,
            adminToken: evento.adminToken!,
          );
        } catch (e) {
          debugPrint('No se pudo cerrar el evento en el backend: $e');
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Partido cerrado, pero el link público todavía no se actualizó — reintenta cuando tengas internet.',
                ),
              ),
            );
          }
        }
      }

      if (context.mounted) {
        await _mostrarAnimacionListo(context);
      }
      if (context.mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (context) => ReporteEventoScreen(eventoId: eventoId),
          ),
        );
      }
    }
  }

  /// Para partidos que ya se cerraron local (antes de que existiera el
  /// aviso automatico al backend, o porque fallo por falta de internet
  /// en su momento) — cierra el link publico ahora, a mano.
  Future<void> _cerrarLinkPublico(BuildContext context, WidgetRef ref) async {
    final evento = await ref
        .read(eventoFechaRepositoryProvider)
        .obtenerPorId(eventoId);
    if (evento == null || evento.uuid == null || evento.adminToken == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Este partido no tiene link público generado.'),
          ),
        );
      }
      return;
    }

    try {
      await BackendApi().cerrarEvento(
        eventoIdBackend: evento.uuid!,
        adminToken: evento.adminToken!,
      );
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Link público cerrado.')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('No se pudo cerrar el link público: $e')),
        );
      }
    }
  }

  Future<void> _sincronizar(BuildContext context, WidgetRef ref) async {
    try {
      await ref.read(asistenciasProvider(eventoId).notifier).sincronizar();
      await ref.read(jugadoresProvider.notifier).cargar();

      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Sincronizado')));
      }

      final duplicados = ref
          .read(jugadoresProvider.notifier)
          .duplicadosPorCelular();
      if (duplicados.isNotEmpty && context.mounted) {
        await _resolverDuplicadosCelular(context, ref, duplicados);
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Error al sincronizar: $e')));
      }
    }
  }

  Widget _dato(
    String etiqueta,
    double valor, {
    double tamanoEtiqueta = 12,
    double tamanoValor = 18,
  }) {
    return Column(
      children: [
        Text(etiqueta, style: TextStyle(fontSize: tamanoEtiqueta)),
        Text(
          valor.toStringAsFixed(0),
          style: TextStyle(fontSize: tamanoValor, fontWeight: FontWeight.bold),
        ),
      ],
    );
  }

  /// Lista de asistencias de una sola pestaña (pagaron o faltan) — misma
  /// lógica de antes (swipe para borrar, checkbox para marcar pago), solo
  /// que ahora recibe la sublista ya filtrada en vez de todas juntas.
  Widget _listaAsistencias(
    BuildContext context,
    WidgetRef ref,
    List<Map<String, dynamic>> lista,
    bool cerrado,
    double? cuotaPorPersona, {
    required String mensajeVacio,
  }) {
    return RefreshIndicator(
      onRefresh: () => _sincronizar(context, ref),
      child: lista.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                const SizedBox(height: 160),
                Center(child: Text(mensajeVacio)),
              ],
            )
          : ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.only(bottom: 88),
              itemCount: lista.length,
              itemBuilder: (context, index) {
                final fila = lista[index];
                final pagado = fila['estado'] == EstadoAsistencia.pagado;
                return Dismissible(
                  key: ValueKey(fila['id']),
                  direction: cerrado
                      ? DismissDirection.none
                      : DismissDirection.endToStart,
                  background: Container(
                    color: Colors.red,
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: const Icon(Icons.delete, color: Colors.white),
                  ),
                  confirmDismiss: (_) => _confirmarEliminarAsistencia(
                    context,
                    fila['nombre_jugador'] as String,
                  ),
                  onDismissed: (_) => ref
                      .read(asistenciasProvider(eventoId).notifier)
                      .eliminar(fila['id'] as int),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    color: pagado
                        ? Colors.green.withValues(alpha: 0.15)
                        : Colors.transparent,
                    child: CheckboxListTile(
                      value: pagado,
                      title: Text(fila['nombre_jugador'] as String),
                      subtitle: Text(
                        pagado
                            ? '${fila['metodo_pago']} · ${fila['monto_pagado']}'
                            : 'Debe',
                      ),
                      onChanged: cerrado
                          ? null
                          : (marcado) async {
                              if (marcado == true) {
                                await _mostrarDialogoPago(
                                  context,
                                  ref,
                                  fila,
                                  cuotaPorPersona: cuotaPorPersona,
                                );
                              } else {
                                await ref
                                    .read(
                                      asistenciasProvider(eventoId).notifier,
                                    )
                                    .desmarcar(fila['id'] as int);
                              }
                            },
                    ),
                  ),
                );
              },
            ),
    );
  }

  /// Arma la lista "Nombre - Carnet" de todos los anotados (pagados y no
  /// pagados) y la copia al portapapeles, para que el organizador se la
  /// pueda pasar directo al club cuando el partido pide carnet. A quien
  /// no cargó carnet (agregado a mano en la app, p. ej.) se lo marca como
  /// "(sin carnet)" en vez de omitirlo de la lista.
  Future<void> _copiarListaConCarnet(
    BuildContext context,
    List<Map<String, dynamic>> asistencias,
  ) async {
    if (asistencias.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Todavía no hay nadie anotado.')),
      );
      return;
    }

    final lineas = asistencias.map((fila) {
      final nombre = fila['nombre_jugador'] as String;
      final carnet = fila['carnet'] as String?;
      final extension = fila['carnet_extension'] as String?;
      if (carnet == null || carnet.trim().isEmpty) {
        return '$nombre - (sin carnet)';
      }
      final carnetCompleto = (extension != null && extension.trim().isNotEmpty)
          ? '$carnet $extension'
          : carnet;
      return '$nombre - $carnetCompleto';
    }).join('\n');

    await Clipboard.setData(ClipboardData(text: lineas));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Lista con carnet copiada al portapapeles.')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final asistencias = ref.watch(asistenciasProvider(eventoId));
    final resumen = ref.watch(cajaChicaProvider(eventoId));
    final eventoAsync = ref.watch(eventoFechaProvider(eventoId));
    final cerrado = eventoAsync.value?.estado == EstadoEventoFecha.finalizado;
    final cuotaPorPersona = eventoAsync.value?.cuotaPorPersona;

    final pagados = asistencias
        .where((f) => f['estado'] == EstadoAsistencia.pagado)
        .toList();
    final faltan = asistencias
        .where((f) => f['estado'] != EstadoAsistencia.pagado)
        .toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Panel de cobros'),
        actions: [
          IconButton(
            icon: const Icon(Icons.share),
            tooltip: 'Compartir link',
            onPressed: () => _compartir(context, eventoAsync.value),
          ),
          PopupMenuButton<String>(
            onSelected: (valor) {
              switch (valor) {
                case 'cerrar':
                  _cerrarPartido(context, ref);
                  break;
                case 'editar_titulo':
                  _mostrarDialogoEditarTitulo(context, ref, eventoAsync.value);
                  break;
                case 'editar_cuota':
                  _mostrarDialogoEditarCuota(context, ref, eventoAsync.value);
                  break;
                case 'editar_ubicacion':
                  _mostrarDialogoEditarUbicacion(context, ref, eventoAsync.value);
                  break;
                case 'reporte':
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: ((context) =>
                          ReporteEventoScreen(eventoId: eventoId)),
                    ),
                  );
                  break;
                case 'armar_equipos':
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: ((context) =>
                          ArmarEquiposScreen(eventoId: eventoId)),
                    ),
                  );
                  break;
                case 'cerrar_link':
                  _cerrarLinkPublico(context, ref);
                  break;
                case 'copiar_carnets':
                  _copiarListaConCarnet(context, asistencias);
                  break;
              }
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: 'editar_titulo',
                child: ListTile(
                  leading: Icon(Icons.edit),
                  title: Text('Editar nombre'),
                ),
              ),
              const PopupMenuItem(
                value: 'editar_cuota',
                child: ListTile(
                  leading: Icon(Icons.payments),
                  title: Text('Editar cuota'),
                ),
              ),
              const PopupMenuItem(
                value: 'editar_ubicacion',
                child: ListTile(
                  leading: Icon(Icons.location_on),
                  title: Text('Ubicación (Maps)'),
                ),
              ),
              const PopupMenuItem(
                value: 'reporte',
                child: ListTile(
                  leading: Icon(Icons.bar_chart),
                  title: Text('Ver reporte'),
                ),
              ),
              const PopupMenuItem(
                value: 'armar_equipos',
                child: ListTile(
                  leading: Icon(Icons.groups),
                  title: Text('Armar equipos'),
                ),
              ),
              if (eventoAsync.value?.pedirCarnet == true)
                const PopupMenuItem(
                  value: 'copiar_carnets',
                  child: ListTile(
                    leading: Icon(Icons.badge),
                    title: Text('Copiar lista con carnet'),
                  ),
                ),
              if (!cerrado)
                const PopupMenuItem(
                  value: 'cerrar',
                  child: ListTile(
                    leading: Icon(Icons.flag),
                    title: Text('Cerrar partido'),
                  ),
                ),
              if (cerrado)
                const PopupMenuItem(
                  value: 'cerrar_link',
                  child: ListTile(
                    leading: Icon(Icons.link_off),
                    title: Text('Cerrar link público'),
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          if (cerrado)
            Container(
              width: double.infinity,
              color: Colors.grey.shade800,
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.lock, size: 16, color: Colors.white),
                  SizedBox(width: 6),
                  Text(
                    'Partido cerrado',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          eventoAsync.when(
            data: (evento) => _tarjetaQr(
              context,
              ref,
              evento?.qrImagenPath,
              _factorEncogidoQr,
            ),
            loading: () => const SizedBox.shrink(),
            error: (_, _) => const SizedBox.shrink(),
          ),
          Card(
            margin: const EdgeInsets.all(12),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOut,
              // Se achica con el mismo scroll que el QR, pero mucho menos
              // — solo el padding y el tamaño de letra, nunca desaparece.
              padding: EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 16 - 10 * _factorEncogidoQr,
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _dato(
                        'Recaudado',
                        resumen.recaudado,
                        tamanoEtiqueta: 12 - 2 * _factorEncogidoQr,
                        tamanoValor: 18 - 4 * _factorEncogidoQr,
                      ),
                      _dato(
                        'Meta',
                        resumen.meta,
                        tamanoEtiqueta: 12 - 2 * _factorEncogidoQr,
                        tamanoValor: 18 - 4 * _factorEncogidoQr,
                      ),
                      _dato(
                        resumen.excedente > 0 ? 'Excedente' : 'Falta',
                        resumen.excedente > 0
                            ? resumen.excedente
                            : resumen.deficit,
                        tamanoEtiqueta: 12 - 2 * _factorEncogidoQr,
                        tamanoValor: 18 - 4 * _factorEncogidoQr,
                      ),
                    ],
                  ),
                  if (cuotaPorPersona != null && _factorEncogidoQr < 0.7)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        'Cuota por persona: ${cuotaPorPersona.toStringAsFixed(0)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Column(
              children: [
                TabBar(
                  controller: _tabController,
                  tabs: [
                    Tab(text: 'Pagaron (${pagados.length})'),
                    Tab(text: 'Faltan (${faltan.length})'),
                  ],
                ),
                Expanded(
                  // Un solo listener arriba de las dos listas: cualquiera
                  // de las dos que se scrollee avisa acá, y con eso se
                  // calcula cuánto se encoge el QR de arriba.
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notificacion) {
                      final nuevoFactor =
                          (notificacion.metrics.pixels / _umbralEncogerQr)
                              .clamp(0.0, 1.0);
                      if ((nuevoFactor - _factorEncogidoQr).abs() > 0.01) {
                        setState(() => _factorEncogidoQr = nuevoFactor);
                      }
                      return false;
                    },
                    child: TabBarView(
                      controller: _tabController,
                      children: [
                        _listaAsistencias(
                          context,
                          ref,
                          pagados,
                          cerrado,
                          cuotaPorPersona,
                          mensajeVacio: 'Nadie pagó todavía.',
                        ),
                        _listaAsistencias(
                          context,
                          ref,
                          faltan,
                          cerrado,
                          cuotaPorPersona,
                          mensajeVacio: asistencias.isEmpty
                              ? 'Nadie registrado todavía. Usa el botón + para agregar.'
                              : '¡Todos pagaron! 🎉',
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      floatingActionButton: cerrado
          ? null
          : FloatingActionButton(
              onPressed: () => _mostrarDialogoAgregarJugador(context, ref),
              tooltip: 'Añadir Jugador en Cancha',
              child: const Icon(Icons.person_add),
            ),
    );
  }
}

import 'package:sqflite/sqflite.dart';
import '../models/constantes.dart';
import 'db_helper.dart';

class AsistenciaCobroRepository {
  Future<Database> get _db async => DBHelper.instance.database;

  Future<int> inscribir({
    required int eventoId,
    required int jugadorId,
    String? uuid,
    double montoPagado = 0,
    String? metodoPagoSugerido,
    String? carnet,
    String? carnetExtension,
  }) async {
    final db = await _db;
    return db.insert('Asistencias_Cobros', {
      'uuid': uuid,
      'evento_id': eventoId,
      'jugador_id': jugadorId,
      'monto_pagado': montoPagado,
      'metodo_pago': null,
      'metodo_pago_sugerido': metodoPagoSugerido,
      'estado': EstadoAsistencia.debe,
      'carnet': carnet,
      'carnet_extension': carnetExtension,
      'creado_en': DateTime.now().toIso8601String(),
    });
  }

  /// El uuid de la confirmacion del backend que originó esta asistencia
  /// (null si fue agregada manualmente en la app, sin pasar por la web).
  /// Lo usa el provider para saber si hay que avisarle al backend cuando
  /// cambia el estado de pago.
  Future<String?> obtenerUuid(int id) async {
    final db = await _db;
    final filas = await db.query(
      'Asistencias_Cobros',
      columns: ['uuid'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (filas.isEmpty) return null;
    return filas.first['uuid'] as String?;
  }

  /// Dado el uuid de una confirmación ya sincronizada, el jugador_id que
  /// quedó asociado — lo usa el sync (dic/2026) para reflejar una
  /// corrección de nombre que el invitado hizo desde la web (por typo)
  /// *después* de que esa confirmación ya se había sincronizado una vez
  /// (si todavía no se sincronizó, el nombre nuevo ya llega bien con el
  /// resto de los datos, no hace falta esto).
  Future<int?> jugadorIdPorUuid(String uuid) async {
    final db = await _db;
    final filas = await db.query(
      'Asistencias_Cobros',
      columns: ['jugador_id'],
      where: 'uuid = ?',
      whereArgs: [uuid],
    );
    if (filas.isEmpty) return null;
    return filas.first['jugador_id'] as int?;
  }

  Future<bool> existePorUuid(String uuid) async {
    final db = await _db;
    final filas = await db.query(
      'Asistencias_Cobros',
      where: 'uuid = ?',
      whereArgs: [uuid],
    );
    return filas.isNotEmpty;
  }

  Future<List<Map<String, dynamic>>> obtenerPorEventoConNombre(
    int eventoId,
  ) async {
    final db = await _db;
    return db.rawQuery(
      '''
      SELECT ac.*, j.nombre AS nombre_jugador, j.celular AS celular_jugador
      FROM Asistencias_Cobros ac
      JOIN Jugadores j ON j.id = ac.jugador_id
      WHERE ac.evento_id = ? AND ac.eliminado_manualmente = 0
      ORDER BY j.nombre ASC
    ''',
      [eventoId],
    );
  }

  Future<void> marcarPagado(
    int id, {
    required double montoPagado,
    required String metodoPago,
  }) async {
    final db = await _db;
    await db.update(
      'Asistencias_Cobros',
      {
        'estado': EstadoAsistencia.pagado,
        'monto_pagado': montoPagado,
        'metodo_pago': metodoPago,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> desmarcarPago(int id) async {
    final db = await _db;
    await db.update(
      'Asistencias_Cobros',
      {'estado': EstadoAsistencia.debe, 'metodo_pago': null},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> pagarDeudaTardia({
    required int asistenciaId,
    required int ligaId,
    required double monto,
    required String metodo,
  }) async {
    final db = await _db;
    await db.transaction((txn) async {
      await txn.update(
        'Asistencias_Cobros',
        {
          'estado': EstadoAsistencia.pagado,
          'monto_pagado': monto,
          'metodo_pago': metodo,
        },
        where: 'id = ?',
        whereArgs: [asistenciaId],
      );

      await txn.rawUpdate(
        'UPDATE Ligas_Categorias SET saldo_caja_chica = saldo_caja_chica + ? WHERE id = ?',
        [monto, ligaId],
      );

      final filas = await txn.rawQuery(
        '''
        SELECT ac.evento_id, j.nombre
        FROM Asistencias_Cobros ac
        JOIN Jugadores j ON j.id = ac.jugador_id
        WHERE ac.id = ?
      ''',
        [asistenciaId],
      );
      final nombre = filas.isNotEmpty ? filas.first['nombre'] as String? : null;
      final eventoId = filas.isNotEmpty
          ? filas.first['evento_id'] as int?
          : null;

      await txn.insert('Movimientos_Caja_Chica', {
        'liga_id': ligaId,
        'evento_id': eventoId,
        'monto': monto,
        'descripcion': 'Pago tardío de ${nombre ?? "jugador"}',
        'creado_en': DateTime.now().toIso8601String(),
      });
    });
  }

  Future<double> totalRecaudado(int eventoId) async {
    final db = await _db;
    final resultado = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(monto_pagado), 0) AS total
      FROM Asistencias_Cobros
      WHERE evento_id = ? AND estado = ? AND eliminado_manualmente = 0
    ''',
      [eventoId, EstadoAsistencia.pagado],
    );
    return (resultado.first['total'] as num).toDouble();
  }

  /// Un jugador recién cuenta como "moroso" cuando el partido en el que
  /// debe ya está cerrado — mientras está abierto todavía tiene chance de
  /// pagar, así que no debe aparecer en reportes como deudor todavía.
  Future<List<Map<String, dynamic>>> obtenerMorosos() async {
    final db = await _db;
    return db.rawQuery(
      '''
      SELECT
        lc.id AS liga_id,
        lc.nombre AS nombre_liga,
        j.id AS jugador_id,
        j.nombre,
        COUNT(*) AS partidos_debe,
        SUM(COALESCE(ef.cuota_por_persona, 0) - ac.monto_pagado) AS deuda_total
      FROM Asistencias_Cobros ac
      JOIN Jugadores j ON j.id = ac.jugador_id
      JOIN Eventos_Fechas ef ON ef.id = ac.evento_id
      JOIN Ligas_Categorias lc ON lc.id = ef.liga_id
      WHERE ac.estado = ? AND ac.eliminado_manualmente = 0 AND ef.estado = ?
      GROUP BY lc.id, lc.nombre, j.id, j.nombre
      ORDER BY lc.nombre ASC, deuda_total DESC
    ''',
      [EstadoAsistencia.debe, EstadoEventoFecha.finalizado],
    );
  }

  Future<void> eliminar(int id) async {
    final db = await _db;
    await db.update(
      'Asistencias_Cobros',
      {'eliminado_manualmente': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  /// Solo mira filas activas (no cuenta una que el admin ya eliminó) — si
  /// no, un jugador borrado de un partido nunca podría volver a anotarse
  /// ahí, ni a mano desde la app ni sincronizando una confirmación nueva
  /// de la web.
  Future<bool> existeParaEventoYJugador(int eventoId, int jugadorId) async {
    final db = await _db;
    final filas = await db.query(
      'Asistencias_Cobros',
      where: 'evento_id = ? AND jugador_id = ? AND eliminado_manualmente = 0',
      whereArgs: [eventoId, jugadorId],
    );
    return filas.isNotEmpty;
  }
}

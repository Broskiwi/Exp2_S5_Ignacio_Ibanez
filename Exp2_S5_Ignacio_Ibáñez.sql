-- ============================================================================
-- Actividad Sumativa 2: Manejando excepciones para controlar errores en un bloque PL/SQL anónimo complejo
-- CASO 1 - Dolphin Consulting
-- Cálculo de asignaciones mensuales a profesionales
-- ============================================================================

-- Eliminar secuencia si existe
BEGIN
   EXECUTE IMMEDIATE 'DROP SEQUENCE sq_errores';
EXCEPTION
   WHEN OTHERS THEN NULL;
END;
/

-- Crear secuencia para IDs de errores
CREATE SEQUENCE sq_errores START WITH 1 INCREMENT BY 1 NOCACHE;

-- Variables bind: período (MMYYYY) y límite de asignación
VARIABLE bnd_periodo VARCHAR2(6)
VARIABLE bnd_limite  NUMBER

-- Asignar valores: período junio 2021 y límite de $250.000
EXECUTE :bnd_periodo := '062021';
EXECUTE :bnd_limite  := 250000;

-- Limpiar tablas de resultado para nueva ejecución
TRUNCATE TABLE detalle_asignacion_mes;
TRUNCATE TABLE resumen_mes_profesion;
TRUNCATE TABLE errores_proceso;

-- ============================================================================
-- BLOQUE PL/SQL ANÓNIMO PRINCIPAL
-- ============================================================================
DECLARE
   -- VARRAY: porcentajes de movilización por comuna
   -- Posiciones: Santiago(2%), Ñuñoa(4%), La Reina(5%), La Florida(7%), Macul(9%)
   TYPE t_porc_movil IS VARRAY(5) OF NUMBER;
   v_pmov t_porc_movil := t_porc_movil(2, 4, 5, 7, 9);

   -- RECORD: almacena cálculos de asignaciones por profesional
   TYPE t_calc IS RECORD (
      nro_asesorias    NUMBER,
      tot_honorarios   NUMBER,
      asig_movil       NUMBER,
      asig_tpcont      NUMBER,
      asig_profesion   NUMBER,
      tot_asignaciones NUMBER
   );
   v_calc t_calc;

   -- Variables locales: reciben valores desde bind
   v_periodo VARCHAR2(6);
   v_limite  NUMBER;

   -- Variables auxiliares: descomponen período en mes y año
   v_mes  NUMBER(2);
   v_anno NUMBER(4);

   -- Variables: almacenan porcentajes recuperados de tablas
   v_incentivo  tipo_contrato.incentivo%TYPE;
   v_porc_prof  porcentaje_profesion.asignacion%TYPE;

   -- Variables: capturan código y mensaje de error Oracle
   v_err_cod NUMBER;
   v_err_msg VARCHAR2(300);

   -- Excepción definida por usuario: validar límite de asignación
   ex_excede_limite EXCEPTION;

   -- CURSOR SIN PARÁMETROS: obtiene datos básicos de profesionales
   -- Ordenado por: profesión, apellido paterno, nombre
   CURSOR c_prof IS
      SELECT p.numrun_prof, p.dvrun_prof,
             p.appaterno, p.apmaterno, p.nombre,
             p.sueldo, p.cod_profesion, p.cod_tpcontrato,
             pr.nombre_profesion, c.nom_comuna
        FROM profesional p
        JOIN profesion pr ON p.cod_profesion = pr.cod_profesion
        JOIN comuna    c  ON p.cod_comuna    = c.cod_comuna
       ORDER BY pr.nombre_profesion, p.appaterno, p.nombre;

   -- CURSOR CON PARÁMETROS: cuenta asesorías y suma honorarios del período
   CURSOR c_ases (p_run NUMBER, p_mes NUMBER, p_anno NUMBER) IS
      SELECT COUNT(*) AS nro, NVL(SUM(honorario), 0) AS tot
        FROM asesoria
       WHERE numrun_prof = p_run
         AND EXTRACT(MONTH FROM inicio_asesoria) = p_mes
         AND EXTRACT(YEAR  FROM inicio_asesoria) = p_anno;

   -- CURSOR: genera resumen por profesión ordenado alfabéticamente
   CURSOR c_resumen IS
      SELECT profesion,
             SUM(nro_asesorias)            AS tot_ases,
             SUM(monto_honorarios)         AS tot_hon,
             SUM(monto_movil_extra)        AS tot_mov,
             SUM(monto_asig_tipocont)      AS tot_tpc,
             SUM(monto_asig_profesion)     AS tot_prf,
             SUM(monto_total_asignaciones) AS tot_asg
        FROM detalle_asignacion_mes
       GROUP BY profesion
       ORDER BY profesion;

BEGIN
   -- Copiar valores bind a variables locales (necesario para usarlas en DML)
   v_periodo := :bnd_periodo;
   v_limite  := :bnd_limite;

   -- Extraer mes y año desde período en formato MMYYYY
   v_mes  := TO_NUMBER(SUBSTR(v_periodo, 1, 2));
   v_anno := TO_NUMBER(SUBSTR(v_periodo, 3, 4));

   -- Procesar cada profesional registrado en el sistema
   FOR rp IN c_prof LOOP

      -- (1) Obtener cantidad y monto total de asesorías del período
      OPEN  c_ases(rp.numrun_prof, v_mes, v_anno);
      FETCH c_ases INTO v_calc.nro_asesorias, v_calc.tot_honorarios;
      CLOSE c_ases;

      -- (2) Calcular asignación de movilización según comuna y límites
      v_calc.asig_movil := 0;
      IF    rp.nom_comuna = 'SANTIAGO'   AND v_calc.tot_honorarios < 350000 THEN
         v_calc.asig_movil := ROUND(v_calc.tot_honorarios * v_pmov(1) / 100);
      ELSIF rp.nom_comuna = 'ÑUÑOA'                                          THEN
         v_calc.asig_movil := ROUND(v_calc.tot_honorarios * v_pmov(2) / 100);
      ELSIF rp.nom_comuna = 'LA REINA'   AND v_calc.tot_honorarios < 400000 THEN
         v_calc.asig_movil := ROUND(v_calc.tot_honorarios * v_pmov(3) / 100);
      ELSIF rp.nom_comuna = 'LA FLORIDA' AND v_calc.tot_honorarios < 800000 THEN
         v_calc.asig_movil := ROUND(v_calc.tot_honorarios * v_pmov(4) / 100);
      ELSIF rp.nom_comuna = 'MACUL'      AND v_calc.tot_honorarios < 680000 THEN
         v_calc.asig_movil := ROUND(v_calc.tot_honorarios * v_pmov(5) / 100);
      END IF;

      -- (3) Obtener incentivo desde TIPO_CONTRATO y calcular asignación
      SELECT incentivo
        INTO v_incentivo
        FROM tipo_contrato
       WHERE cod_tpcontrato = rp.cod_tpcontrato;
      v_calc.asig_tpcont := ROUND(v_calc.tot_honorarios * v_incentivo / 100);

      -- (4) Obtener porcentaje desde PORCENTAJE_PROFESION y calcular asignación
      --     Controlar NO_DATA_FOUND y cualquier otro error Oracle
      BEGIN
         SELECT asignacion
           INTO v_porc_prof
           FROM porcentaje_profesion
          WHERE cod_profesion = rp.cod_profesion;
         v_calc.asig_profesion := ROUND(rp.sueldo * v_porc_prof / 100);
      EXCEPTION
         WHEN NO_DATA_FOUND THEN
            -- No existe registro de porcentaje para esta profesión
            v_err_cod := SQLCODE;
            v_err_msg := SQLERRM;
            v_calc.asig_profesion := 0;
            INSERT INTO errores_proceso VALUES (
               sq_errores.NEXTVAL,
               v_err_cod || ' - ' || v_err_msg,
               'No existe porcentaje de profesión para profesional RUN ' ||
               rp.numrun_prof || '-' || rp.dvrun_prof ||
               '. Se asigna valor 0 a la asignación por profesión.');
         WHEN OTHERS THEN
            -- Cualquier otro error Oracle al recuperar el porcentaje
            v_err_cod := SQLCODE;
            v_err_msg := SQLERRM;
            v_calc.asig_profesion := 0;
            INSERT INTO errores_proceso VALUES (
               sq_errores.NEXTVAL,
               v_err_cod || ' - ' || v_err_msg,
               'Error Oracle al recuperar porcentaje de profesión para RUN ' ||
               rp.numrun_prof || '-' || rp.dvrun_prof ||
               '. Se asigna valor 0 a la asignación por profesión.');
      END;

      -- (5) Calcular total de asignaciones del profesional
      v_calc.tot_asignaciones := v_calc.asig_movil
                              +  v_calc.asig_tpcont
                              +  v_calc.asig_profesion;

      -- (6) Validar que el total no exceda el límite definido por la empresa
      BEGIN
         IF v_calc.tot_asignaciones > v_limite THEN
            RAISE ex_excede_limite;
         END IF;
      EXCEPTION
         WHEN ex_excede_limite THEN
            -- Total supera el límite, registrar error y reemplazar por límite máximo
            INSERT INTO errores_proceso VALUES (
               sq_errores.NEXTVAL,
               'Excede monto límite de asignaciones',
               'Profesional RUN ' || rp.numrun_prof || '-' || rp.dvrun_prof ||
               ': total calculado ' || v_calc.tot_asignaciones ||
               ' supera el límite ' || v_limite ||
               '. Se reemplaza por el monto límite definido.');
            v_calc.tot_asignaciones := v_limite;
      END;

      -- (7) Insertar registro del profesional en tabla detalle
      INSERT INTO detalle_asignacion_mes VALUES (
         v_mes,
         v_anno,
         rp.numrun_prof || '-' || rp.dvrun_prof,
         rp.appaterno || ' ' || rp.apmaterno || ' ' || rp.nombre,
         rp.nombre_profesion,
         v_calc.nro_asesorias,
         v_calc.tot_honorarios,
         v_calc.asig_movil,
         v_calc.asig_tpcont,
         v_calc.asig_profesion,
         v_calc.tot_asignaciones);

   END LOOP;

   -- (8) Generar tabla de resumen agrupando por profesión
   FOR rr IN c_resumen LOOP
      INSERT INTO resumen_mes_profesion VALUES (
         v_anno * 100 + v_mes,
         rr.profesion,
         rr.tot_ases,
         rr.tot_hon,
         rr.tot_mov,
         rr.tot_tpc,
         rr.tot_prf,
         rr.tot_asg);
   END LOOP;

   -- Confirmar transacción solo si el proceso se ejecutó correctamente
   COMMIT;

EXCEPTION
   WHEN OTHERS THEN
      -- Capturar errores no controlados, revertir cambios y registrar error
      v_err_cod := SQLCODE;
      v_err_msg := SQLERRM;
      ROLLBACK;
      INSERT INTO errores_proceso VALUES (
         sq_errores.NEXTVAL,
         v_err_cod || ' - ' || v_err_msg,
         'Error general no controlado durante la ejecución del bloque.');
      COMMIT;
END;
/

-- Mostrar resultados del proceso
SELECT * FROM detalle_asignacion_mes;
SELECT * FROM resumen_mes_profesion;
SELECT * FROM errores_proceso;
-- Habilitar mensajes por DBMS_OUTPUT para imprimir mensajes durante el manejo
-- de excepciones
SET SERVEROUTPUT ON;

-- Se truncan las tablas DETALLE_APORTE_SBIF y RESUMEN_APORTE_SBIF
TRUNCATE TABLE detalle_aporte_sbif;
TRUNCATE TABLE resumen_aporte_sbif;

-- Variable bind para el año de ejecucion del programa
VAR b_annio NUMBER;
EXEC :b_annio := EXTRACT(YEAR FROM SYSDATE);

-- Bloque PL/SQL
DECLARE
    -- Declaracion de VARRAY con tipos de transaccion
    TYPE tp_varray_ttransaccion IS VARRAY(2) OF VARCHAR2(50);
    varray_ttransaccion tp_varray_ttransaccion;
    
    -- Declaracion de cursor CR_DETALLE que contiene el detalle de cada 
    -- transaccion (avance y super avance)
    CURSOR cr_detalle IS
        SELECT
            c.numrun,
            c.dvrun,
            t.nro_tarjeta AS nro_tarjeta,
            t.nro_transaccion AS nro_transaccion,
            t.fecha_transaccion AS fecha,
            tt.nombre_tptran_tarjeta AS tipo_transaccion,
            t.monto_total_transaccion AS monto,
            ta.porc_aporte_sbif AS porc_aporte
        FROM transaccion_tarjeta_cliente t
            JOIN tarjeta_cliente tc ON t.nro_tarjeta = tc.nro_tarjeta
            JOIN cliente c ON tc.numrun = c.numrun
            JOIN tipo_transaccion_tarjeta tt 
                ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
            -- NON EQUI JOIN  para obtener porcentaje de aporte al SBIF
            LEFT JOIN tramo_aporte_sbif ta
                ON t.monto_total_transaccion
                    BETWEEN ta.tramo_inf_av_sav AND ta.tramo_sup_av_sav
        -- Solo se consideran los avances y super avances hechos en el presente
        -- año (se usa variable bind para filtrar por año)
        WHERE EXTRACT(YEAR FROM t.fecha_transaccion) = :b_annio AND
            tt.nombre_tptran_tarjeta LIKE '%Avance%'
        ORDER BY t.fecha_transaccion ASC, c.numrun ASC;
    
    -- Declaracion de registro REG_DETALLE, que se usara para almacenar y 
    -- procesar los datos de cada fila contenida en el cursor CR_DETALLE
    reg_det cr_detalle%ROWTYPE;
    
    -- Declaracion de cursor con parametro CR_RESUMEN que contiene el monto
    -- de cada avance/super avance solicitados el presente año. El parametro
    -- p_mes permite filtrar los resultados por mes
    CURSOR cr_resumen(p_mes NUMBER) IS
        SELECT
            tt.nombre_tptran_tarjeta AS tipo_transaccion,
            t.monto_total_transaccion AS monto,
            NVL(ta.porc_aporte_sbif, 0) AS porc_aporte
        FROM transaccion_tarjeta_cliente t
            JOIN tipo_transaccion_tarjeta tt 
                ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
            LEFT JOIN tramo_aporte_sbif ta
                ON t.monto_total_transaccion 
                    BETWEEN ta.tramo_inf_av_sav AND ta.tramo_sup_av_sav
        -- Solo se consideran los avances/super avances solicitados el presente
        -- año. Se filtran tambien por mes usando parametro
        WHERE EXTRACT(YEAR FROM t.fecha_transaccion) = :b_annio AND
            EXTRACT(MONTH FROM t.fecha_transaccion) = p_mes AND
            tt.nombre_tptran_tarjeta LIKE '%Avance%';
    
    -- Declaracion de otras variables
    v_tipo_transaccion detalle_aporte_sbif.tipo_transaccion%TYPE;
    v_aporte NUMBER;
    v_contador_det NUMBER := 0;
    v_total_detalles NUMBER;
    v_mes_annio resumen_aporte_sbif.mes_anno%TYPE;
    v_total_av NUMBER;
    v_aporte_av NUMBER;
    v_total_sav NUMBER;
    v_aporte_sav NUMBER;
    v_contador_res NUMBER;
    v_total_resumenes NUMBER;
    v_aporte_res NUMBER;
    
    -- Variables para manejo de excepciones
    v_codigo_error NUMBER;
    v_mensaje_error VARCHAR2(300);
    
    -- Definicion de excepcion no predefinida (la excepcion esta definida, pero
    -- no tiene nombre asociado). Se le asigna el nombre EXC_SIN_TRAMO_PORC
    exc_sin_tramo_porc EXCEPTION;
    PRAGMA EXCEPTION_INIT(exc_sin_tramo_porc, -1400);
    
    -- Excepcion definida por usuario
    exc_sin_av_o_sav EXCEPTION;
    
BEGIN

    -- Se define el VARRAY con los tipos de transaccion (avance y super avance)
    varray_ttransaccion := tp_varray_ttransaccion('Avance en Efectivo', 
        'Súper Avance en Efectivo');
        
    -- Se obtiene la cantidad total de avances y super avances realizados
    -- durante el año pasado y se guarda en la variable V_TOTAL_DETALLES
    SELECT
        COUNT(*)
    INTO v_total_detalles
    FROM transaccion_tarjeta_cliente t
        JOIN tipo_transaccion_tarjeta tt 
            ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
    WHERE EXTRACT(YEAR FROM t.fecha_transaccion) = :b_annio AND
        tt.nombre_tptran_tarjeta LIKE '%Avance%';
        
    -- Procesamiento del cursor CR_DETALLE para poblar la tabla 
    -- DETALLE_APORTE_SBIF (se usa LOOP para procesar las filas del cursor)
    OPEN cr_detalle;
    LOOP
        -- Se guardan los datos de cada fila en el registro REG_DET
        FETCH cr_detalle INTO reg_det;
            -- Si no hay mas filas, se termina el loop
            EXIT WHEN cr_detalle%NOTFOUND;
            
            -- Se calcula el aporte al SBIF segun monto de transaccion y 
            -- porcentaje de aporte (se redondea el resultado)
            v_aporte := ROUND(reg_det.monto / 100 * reg_det.porc_aporte);
            
            -- Bloque anidado para manejo de excepcion
            BEGIN
                -- Se usa CASE para guardar el tipo de transaccion en una variable,
                -- ya que los tildes en la columna NOMBRE_TPTRAN_TARJETA de la tabla
                -- TIPO_TRANSACCION_TARJETA venian mal formateados. Se usa el
                -- VARRAY con los tipos de transaccion
                CASE
                    WHEN reg_det.tipo_transaccion = 'Avance en Efectivo'
                        THEN v_tipo_transaccion := varray_ttransaccion(1);
                    WHEN reg_det.tipo_transaccion LIKE 'S%per Avance en Efectivo'
                        THEN v_tipo_transaccion := varray_ttransaccion(2);
                END CASE;
            -- Manejo de excepcion
            EXCEPTION
                /*
                Se maneja una excepcion predefinida.
                Al procesar cada transaccion con CASE para guardar un tipo
                de transaccion en la variable v_tipo_transaccion, si el tipo 
                de transaccion obtenido en la consulta SELECT no corresponde 
                a ninguno de los definidos en el CASE, se producira la 
                excepcion CASE_NOT_FOUND. 
                Si ocurre, se asigna el tipo de transaccion "Otro" a la
                variable v_tipo_transaccion.
                Se añade el manejo de esta excepcion como medida de precaucion
                adicional ante el error en el formateo de los tildes en la 
                columna NOMBRE_TPTRAN_TARJETA de la tabla TIPO_TRANSACCION_TARJETA
                */
                WHEN CASE_NOT_FOUND THEN
                    v_tipo_transaccion := 'Otro';
            END;
            
            -- Bloque anidado para insercion de datos en tabla
            -- DETALLE_APORTE_SBIF
            BEGIN
                INSERT INTO detalle_aporte_sbif (
                    numrun,
                    dvrun,
                    nro_tarjeta,
                    nro_transaccion,
                    fecha_transaccion,
                    tipo_transaccion,
                    monto_transaccion,
                    aporte_sbif
                ) VALUES (
                    reg_det.numrun,
                    reg_det.dvrun,
                    reg_det.nro_tarjeta,
                    reg_det.nro_transaccion,
                    reg_det.fecha,
                    v_tipo_transaccion,
                    reg_det.monto,
                    v_aporte
                );
                -- Manejo de excepciones
                EXCEPTION
                    /*
                    Se maneja una excepcion no predefinida. En el caso de que
                    una transaccion tenga un porcentaje de aporte igual a NULL
                    (ocurre cuando el monto total de la transaccion no entra en
                    ninguno de los tramos de la tabla TRAMO_APORTE_SBIF), la
                    variable v_aporte sera igual a NULL, lo que generara una
                    excepcion al intentar insertarla en la tabla 
                    DETALLE_APORTE_SBIF, puesto que la columna APORTE_SBIF
                    no admite valores NULL
                    (Para probar esta excepcion, se puede modificar el NON EQUI
                    JOIN en la subconsulta que crea el cursor CR_DETALLE, por
                    ejemplo: 
                    LEFT JOIN tramo_aporte_sbif ta
                        ON t.monto_total_transaccion / 10 
                            BETWEEN ta.tramo_inf_av_sav AND ta.tramo_sup_av_sav
                    el cambio anterior deberia generar valores NULL para la 
                    columna PORC_APORTE del cursor CR_DETALLE)
                    */
                    WHEN exc_sin_tramo_porc THEN
                        -- Si ocurre la excepcion, se imprime el numero de 
                        -- tarjeta, transaccion y el codigo y mensaje de error
                        v_codigo_error := SQLCODE;
                        v_mensaje_error := SQLERRM;
                        DBMS_OUTPUT.PUT_LINE('Error en insercion en '||
                            'tabla DETALLE_APORTE_SBIF:');
                        DBMS_OUTPUT.PUT_LINE('- Nro tarjeta: ' || 
                            reg_det.nro_tarjeta);
                        DBMS_OUTPUT.PUT_LINE('- Nro transaccion: ' || 
                            reg_det.nro_transaccion);
                        DBMS_OUTPUT.PUT_LINE('- Codigo de error: ' || 
                            v_codigo_error);
                        DBMS_OUTPUT.PUT_LINE('- Mensaje de error: ' || 
                            v_mensaje_error);
                        DBMS_OUTPUT.PUT_LINE('');
                END;
            
            -- Al final de cada iteracion, se suma 1 al contador
            v_contador_det := v_contador_det + 1;  
    
    END LOOP;
    -- Se cierra el cursor CR_DETALLE al salir del LOOP
    CLOSE cr_detalle;
    
    -- Si todos los avances/super avances se procesaron correctamente (el 
    -- contador es igual al total de transacciones), se confirman los cambios
    -- con COMMIT. Si no, se hace ROLLBACK
    IF v_contador_det = v_total_detalles THEN
        COMMIT;
    ELSE
        ROLLBACK;
    END IF;
    
    -- Procesamiento del cursor CR_RESUMEN para poblar la tabla 
    -- RESUMEN_APORTE_SBIF (se usa LOOP FOR de 1 a 12 para procesar cada mes 
    -- del año)
    FOR mes IN 1..12 LOOP
    
        -- Se reincia el contador de transacciones procesadas
        v_contador_res := 0;
        
        -- Se obtiene la cantidad total de avances/super avances solicitados
        -- en el mes
        SELECT
            COUNT(*)
        INTO v_total_resumenes
        FROM transaccion_tarjeta_cliente t
            JOIN tipo_transaccion_tarjeta tt 
                ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
        WHERE EXTRACT(YEAR FROM t.fecha_transaccion) = :b_annio AND
            EXTRACT(MONTH FROM t.fecha_transaccion) = mes AND
            tt.nombre_tptran_tarjeta LIKE '%Avance%';
    
        -- Se concatena el mes que se esta procesando y año actual y se guarda
        -- en una variable
        v_mes_annio := LPAD(mes, 2, '0') || :b_annio;
    
        -- Se reinicia el monto y aporte por avance/super avance del mes
        v_total_av := 0;
        v_aporte_av := 0;
        v_total_sav := 0;
        v_aporte_sav := 0;
        
        -- Se procesa cada fila contenida en el cursor CR_RESUMEN, para el mes
        -- correspondiente
        FOR reg_res IN cr_resumen(mes) LOOP
            -- Se calcula el aporte por la transaccion segun monto y porcentaje
            v_aporte_res := ROUND(reg_res.monto / 100 * reg_res.porc_aporte);
            
            -- Se suma el monto y aporte de la transaccion al total mensual por
            -- avance o super avance segun el tipo de la transaccion (se usa IF)
            IF reg_res.tipo_transaccion = 'Avance en Efectivo' THEN
                v_total_av := v_total_av + reg_res.monto;
                v_aporte_av := v_aporte_av + v_aporte_res;
            ELSIF reg_res.tipo_transaccion LIKE 'S%per Avance en Efectivo' THEN
                v_total_sav := v_total_sav + reg_res.monto;
                v_aporte_sav := v_aporte_sav + v_aporte_res;
            END IF;
            
            v_contador_res := v_contador_res + 1;
            
        END LOOP;
        
        -- Bloque anidado para manejo de excepcion
        BEGIN
            IF v_total_av > 0 OR v_total_sav > 0 THEN
                -- Una vez que se han procesado todos los avances/super avances
                -- del mes, se insertan los montos y aportes totales en la tabla
                -- RESUMEN_APORTE_SBIF
                -- Primero se inserta el resumen de avances
                INSERT INTO resumen_aporte_sbif (
                    mes_anno,
                    tipo_transaccion,
                    monto_total_transacciones,
                    aporte_total_abif
                ) VALUES (
                    v_mes_annio,
                    varray_ttransaccion(1),
                    v_total_av,
                    v_aporte_av
                );
            
                -- Luego se inserta el resumen de super avances
                INSERT INTO resumen_aporte_sbif (
                    mes_anno,
                    tipo_transaccion,
                    monto_total_transacciones,
                    aporte_total_abif
                ) VALUES (
                    v_mes_annio,
                    varray_ttransaccion(2),
                    v_total_sav,
                    v_aporte_sav
                );
            ELSE
                -- Si un mes no registra avances o super avances, se levanta
                -- una excepcion
                RAISE exc_sin_av_o_sav;
            END IF;
        -- Manejo de excepcion
        EXCEPTION
            /*
            Manejo de excepcion creada por usuario.
            Si un mes no registra avances o super avances, no se inserta en la
            tabla RESUMEN_APORTE_SBIF (como se muestra en las instrucciones de
            la actividad, que omite los meses sin avances ni super avances).
            Se imprime un mensaje con el mes y el año que produjo la excepcion
            */
            WHEN exc_sin_av_o_sav THEN
                DBMS_OUTPUT.PUT_LINE('Error al insertar datos en tabla ' ||
                    'RESUMEN_APORTE_SBIF:');
                DBMS_OUTPUT.PUT_LINE('No se registraron avances o ' ||
                    'Super avances para el mes: ' || LPAD(mes, 2, 0) ||
                    '-' || :b_annio);
                DBMS_OUTPUT.PUT_LINE('');
        END;
        
        -- Si todas las transacciones del mes se procesaros correctamente (el
        -- contador es igual al total de transacciones), se confirman los 
        -- cambios a la tabla RESUMEN_APORTE_SBIF. Si no, se hace ROLLBACK
        IF v_contador_res = v_total_resumenes THEN
            COMMIT;
        ELSE
            ROLLBACK;
        END IF;
    
    END LOOP;
    
EXCEPTION
    -- Manejo de cualquier otra excepcion durante la ejecucion del bloque PL/SQL
    WHEN OTHERS THEN
        DBMS_OUTPUT.PUT_LINE('Error desconocido:');
        DBMS_OUTPUT.PUT_LINE('- Codigo de error: ' || SQLCODE);
        DBMS_OUTPUT.PUT_LINE('- Mensaje de error: ' || SQLERRM);

END;
/

-- SELECT para leer los datos de la tabla DETALLE_APORTE_SBIF
SELECT * FROM detalle_aporte_sbif
ORDER BY fecha_transaccion ASC, numrun ASC;

-- SELECT para leer los datos de la tabla DETALLE_APORTE_SBIF
SELECT * FROM resumen_aporte_sbif
ORDER BY mes_anno ASC, tipo_transaccion ASC;
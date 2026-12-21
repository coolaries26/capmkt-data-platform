import turtle
import math

from pyautogui import sleep

t = turtle.Turtle()


def project(x, y, z, scale, distance):
    factor = scale / (distance + z)
    x_proj = x * factor
    y_proj = y * factor
    return x_proj, y_proj


def rotate_x(x, y, z, angle):
    rad = math.radians(angle)
    y_rot = y * math.cos(rad) - z * math.sin(rad)
    z_rot = y * math.sin(rad) + z * math.cos(rad)
    return x, y_rot, z_rot


def rotate_y(x, y, z, angle):
    rad = math.radians(angle)
    x_rot = x * math.cos(rad) + z * math.sin(rad)
    z_rot = -x * math.sin(rad) + z * math.cos(rad)
    return x_rot, y, z_rot


def rotate_z(x, y, z, angle):
    rad = math.radians(angle)
    x_rot = x * math.cos(rad) - y * math.sin(rad)
    y_rot = x * math.sin(rad) + y * math.cos(rad)
    return x_rot, y_rot, z


def draw_cube(t, size, angle_x, angle_y, angle_z):
    half_size = size / 2
    vertices = [
        (-half_size, -half_size, -half_size),
        (half_size, -half_size, -half_size),
        (half_size, half_size, -half_size),
        (-half_size, half_size, -half_size),
        (-half_size, -half_size, half_size),
        (half_size, -half_size, half_size),
        (half_size, half_size, half_size),
        (-half_size, half_size, half_size),
    ]

    rotated_vertices = []
    for x, y, z in vertices:
        x_rot, y_rot, z_rot = rotate_x(x, y, z, angle_x)
        x_rot, y_rot, z_rot = rotate_y(x_rot, y_rot, z_rot, angle_y)
        x_rot, y_rot, z_rot = rotate_z(x_rot, y_rot, z_rot, angle_z)
        rotated_vertices.append((x_rot, y_rot))

    edges = [
        (0, 1),
        (1, 2),
        (2, 3),
        (3, 0),
        (4, 5),
        (5, 6),
        (6, 7),
        (7, 4),
        (0, 4),
        (1, 5),
        (2, 6),
        (3, 7),
    ]

    for edge in edges:
        start = rotated_vertices[edge[0]]
        end = rotated_vertices[edge[1]]
        t.penup()
        t.goto(start)
        t.pendown()
        t.goto(end)


def main():
    turtle.bgcolor("black")
    t.color("white")
    t.speed(0)
    size = 400
    angle_x = 0
    angle_y = 0
    angle_z = 0

    while True:
        #        t.clear()
        draw_cube(t, size, angle_x, angle_y, angle_z)
        angle_x += 1
        angle_y += 1
        angle_z += 1
        turtle.update()
        sleep(0.1)
        if angle_x >= 360:
            angle_x = 0
        if angle_y >= 360:
            angle_y = 0
        if angle_z >= 360:
            angle_z = 0
